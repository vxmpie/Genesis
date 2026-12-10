-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local AUTOSTART_PATH = "GenesisHub/autostart.json"

local SUFFIXES = {
    "", "K", "M", "B", "T",
    "Qa", "Qi", "Sx", "Sp", "Oc", "No",
    "Dc", "Ud", "Dd", "Td", "Qad", "Qid", "Sxd", "Spd", "Ocd", "Nod",
    "Vg", "Uvg", "Dvg", "Tvg", "Qavg", "Qivg", "Sxvg", "Spvg", "Ocvg", "Novg",
    "Tg", "Utg", "Dtg", "Ttg", "Qatg", "Qitg", "Sxtg", "Sptg", "Octg", "Notg",
}

local SUFFIX_POW = {}
for idx, suf in ipairs(SUFFIXES) do
    if suf ~= "" then
        SUFFIX_POW[string.lower(suf)] = (idx - 1) * 3
    end
end
SUFFIX_POW["q"] = 15
SUFFIX_POW["qa"] = 15
SUFFIX_POW["qi"] = 18

-- --- Module ---
local State = {
    running = false,
    paused = false,
    updateGuardPaused = false,
    updateGuardInfo = nil,
    doing = "Idle",
    activeMode = "Idle",
    activeTrainStat = nil,
    activeTrainDualStat = nil,
    currentZone = "None",
    combatTarget = "None",
    isDead = false,
    isEvading = false,
    isCombatEngaged = false,
    isCombatRetreating = false,
    isUltraInstinctDodging = false,
    isDumbbellMobSync = false,
    isCounterAttacking = false,
    combatStance = "Idle",
    isBtDamaging = false,
    isSoulAttacking = false,
    isQuestTalking = false,
    isRollingPack = false,
    lastFarmAnchor = nil,
    lastSwapAt = 0,
    lastSelfProjectileAt = 0,
    remoteCount = 0,
    mobKills = 0,
    repKills = 0,
    counterKills = 0,
    deaths = 0,
    griefDeaths = 0,
    proxDodgeCount = 0,
    uiDodgeCount = 0,
    mobDodgeCount = 0,
    visitedJobIds = {},
    startedAt = os.clock(),
    baseline = nil,
}

local connections = {}
local activeDiedConn = nil
local deathTimestamps = {}
local cachedRemote = nil
local remoteCooldowns = {}
local cachedRankInfo = nil
local lastGuiFallbackAt = 0
local cachedGuiStats = {}
local VISITED_CACHE_TTL = 1800
local friendCache = {}
local friendPending = {}
local friendRetryAt = {}

local function getVisitedCachePath()
    return string.format("GenesisHub/cache/visited_servers_%d.json", tonumber(game.PlaceId) or 0)
end

local function ensureCacheDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(function()
        if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
            makefolder("GenesisHub")
        end
        if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
            makefolder("GenesisHub/cache")
        end
    end)
end

local function saveVisitedServers()
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        ensureCacheDir()
        local now = os.time()
        local clean = {}
        for sid, ts in pairs(State.visitedJobIds) do
            if type(sid) == "string" and #sid > 0 then
                local numTs = type(ts) == "number" and ts or now
                if (now - numTs) < VISITED_CACHE_TTL then
                    clean[sid] = numTs
                end
            end
        end
        State.visitedJobIds = clean
        writefile(getVisitedCachePath(), HttpService:JSONEncode(clean))
    end)
end

function State.loadVisitedServers()
    local now = os.time()
    local loaded = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local path = getVisitedCachePath()
            local okEx, exists = pcall(isfile, path)
            if okEx and exists then
                local okRd, raw = pcall(readfile, path)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        for sid, ts in pairs(decoded) do
                            local numTs = tonumber(ts)
                            if type(sid) == "string" and #sid > 0 and numTs and (now - numTs) < VISITED_CACHE_TTL then
                                loaded[sid] = numTs
                            end
                        end
                    end
                end
            end
        end)
    end
    State.visitedJobIds = loaded
    if game.JobId and #game.JobId > 0 then
        State.markServerVisited(game.JobId)
    end
end

function State.markServerVisited(jobId)
    if type(jobId) ~= "string" or #jobId == 0 then
        return
    end
    State.visitedJobIds[jobId] = os.time()
    saveVisitedServers()
end

function State.isServerVisited(jobId)
    if type(jobId) ~= "string" or #jobId == 0 then
        return false
    end
    local ts = State.visitedJobIds[jobId]
    if ts == nil then
        return false
    end
    if ts == true then
        return true
    end
    local numTs = tonumber(ts)
    if not numTs then
        return false
    end
    if (os.time() - numTs) >= VISITED_CACHE_TTL then
        State.visitedJobIds[jobId] = nil
        return false
    end
    return true
end

-- --- Number Formatting & Parsing ---
function State.formatNumber(n)
    local num = tonumber(n)
    if not num then
        return "0"
    end
    if num ~= num then
        return "0"
    end
    local absNum = math.abs(num)
    if absNum < 1000 then
        if absNum == math.floor(absNum) then
            return tostring(math.floor(num))
        end
        return string.format("%.1f", num)
    end
    local tier = math.floor(math.log10(absNum) / 3)
    if tier >= #SUFFIXES then
        return string.format("%.2e", num)
    end
    local scaled = num / (10 ^ (tier * 3))
    local suf = SUFFIXES[tier + 1] or ""
    if math.abs(scaled) >= 100 then
        return string.format("%.1f%s", scaled, suf)
    end
    return string.format("%.2f%s", scaled, suf)
end

local function decodeLetterPow(suf)
    if type(suf) ~= "string" or #suf == 0 or not string.match(suf, "^[a-z]+$") then
        return nil
    end
    local tier = 0
    for i = 1, #suf do
        tier = tier * 26 + (string.byte(suf, i) - 96)
    end
    return tier * 3
end

local function isLetterModeActive(opts)
    if type(opts) == "table" and opts.letterMode == true then
        return true
    end
    local data = State.getClientData()
    if type(data) == "table" and type(data.Settings) == "table" and data.Settings.LetterNumbers == true then
        return true
    end
    return false
end

function State.parseShorthand(str, opts)
    if type(str) == "number" then
        return str
    end
    if type(str) ~= "string" then
        return 0
    end
    local cleaned = string.gsub(str, "[%s,]", "")
    if #cleaned == 0 then
        return 0
    end
    local direct = tonumber(cleaned)
    if direct then
        return direct
    end
    local numPart, sufPart = string.match(cleaned, "^([%+%-]?%d*%.?%d+)([A-Za-z]+)$")
    if numPart and sufPart then
        local base = tonumber(numPart)
        if base then
            local pow = nil
            if isLetterModeActive(opts) and string.match(sufPart, "^[a-z]+$") then
                pow = decodeLetterPow(sufPart)
            end
            if not pow then
                pow = SUFFIX_POW[string.lower(sufPart)]
            end
            if not pow and string.match(sufPart, "^[a-z]+$") then
                pow = decodeLetterPow(sufPart)
            end
            if pow then
                return base * (10 ^ pow)
            end
        end
    end
    return 0
end

-- --- Player & Character Helpers ---
function State.getCharacter()
    return LocalPlayer and LocalPlayer.Character or nil
end

function State.getHRP()
    local char = State.getCharacter()
    return char and char:FindFirstChild("HumanoidRootPart") or nil
end

function State.getHumanoid()
    local char = State.getCharacter()
    return char and char:FindFirstChildOfClass("Humanoid") or nil
end

function State.getHpPercent()
    if State.isDead == true then
        return 0
    end
    local hum = State.getHumanoid()
    if not hum or hum.MaxHealth <= 0 then
        return 100
    end
    return (hum.Health / hum.MaxHealth) * 100
end

-- --- Live ClientPlrData Resolution ---
local function readGuiFallback()
    local now = os.clock()
    if (now - lastGuiFallbackAt) < 1.0 then
        return cachedGuiStats
    end
    lastGuiFallbackAt = now
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    if sg then
        local gemBtn = sg:FindFirstChild("CurrentGemImgBtn")
        if gemBtn then
            local gemLbl = gemBtn:IsA("TextLabel") and gemBtn or gemBtn:FindFirstChildWhichIsA("TextLabel", true)
            if gemLbl and gemLbl.Text and #gemLbl.Text > 0 then
                local tail = string.match(gemLbl.Text, "([%d%.]+[A-Za-z]*)$") or gemLbl.Text
                local parsed = State.parseShorthand(tail)
                if parsed and parsed > 0 then
                    cachedGuiStats.Tokens = parsed
                end
            end
        end
        local shardBtn = sg:FindFirstChild("CurrentShardImgBtn")
        if shardBtn then
            local shardLbl = shardBtn:FindFirstChild("AmountTxtBtn", true)
                or shardBtn:FindFirstChildWhichIsA("TextLabel", true)
                or shardBtn:FindFirstChildWhichIsA("TextButton", true)
                or (shardBtn:IsA("TextButton") and shardBtn)
            if shardLbl and shardLbl.Text and #shardLbl.Text > 0 then
                local tail = string.match(shardLbl.Text, "([%d%.]+[A-Za-z]*)$") or shardLbl.Text
                local parsed = State.parseShorthand(tail)
                if parsed and parsed > 0 then
                    cachedGuiStats.Shards = parsed
                end
            end
        end
    end
    local mf = sg and sg:FindFirstChild("MenuFrame")
    local info = mf and mf:FindFirstChild("InfoFrame")
    if not info then
        return cachedGuiStats
    end
    local keyMap = {
        FS = { "FSTxt", "FistStrengthTxt", "FS" },
        BT = { "BTTxt", "BodyToughnessTxt", "BT" },
        PP = { "PPTxt", "PsychicPowerTxt", "PP" },
        MS = { "MSTxt", "MovementSpeedTxt", "MS" },
        JF = { "JFTxt", "JumpForceTxt", "JF" },
        Tokens = { "TokenTxt", "TokensTxt", "Tokens" },
    }
    for statKey, names in pairs(keyMap) do
        for _, childName in ipairs(names) do
            local obj = info:FindFirstChild(childName, true)
            if obj and obj:IsA("TextLabel") then
                local text = obj.Text or ""
                local tail = string.match(text, "([%d%.]+[A-Za-z]*)$") or text
                local parsed = State.parseShorthand(tail)
                if parsed and parsed > 0 then
                    cachedGuiStats[statKey] = parsed
                    break
                end
            end
        end
    end
    return cachedGuiStats
end

function State.getClientData()
    local ok, data = pcall(function()
        if type(getrenv) == "function" then
            local renv = getrenv()
            if type(renv) == "table" and type(renv._G) == "table" and type(renv._G.ClientPlrData) == "table" then
                return renv._G.ClientPlrData
            end
        end
        if type(_G) == "table" and type(_G.ClientPlrData) == "table" then
            return _G.ClientPlrData
        end
        return nil
    end)
    if ok and type(data) == "table" then
        return data
    end
    return nil
end

function State.isSaveLoaded()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return false
    end
    if data.Finished_SetUpGuiInfo == true then
        return true
    end
    return (tonumber(data.FistStrength) or 0) > 0
        or (tonumber(data.BodyToughness) or 0) > 0
        or (tonumber(data.PsychicPower) or 0) > 0
end

function State.hasFastSkillSpeed()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return false
    end
    local inv = type(data.Inventory) == "table" and data.Inventory or nil
    if inv and inv.x2SkillSpeed == true then
        return true
    end
    return data.x2SkillSpeed == true
end

function State.getServerMovementStats()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 0, 16, 50
    end
    return tonumber(data.EquippedWeight) or 0,
        tonumber(data.WalkSpeed) or 16,
        tonumber(data.JumpPower) or 50
end

function State.getAutoStartStatus()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return { mode = "Unknown", activeForSPTS = false, detail = "FS API unavailable" }
    end
    local okExists, exists = pcall(isfile, AUTOSTART_PATH)
    if not okExists or not exists then
        return { mode = "Off", activeForSPTS = false, detail = "autostart.json missing" }
    end
    local okRead, raw = pcall(readfile, AUTOSTART_PATH)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return { mode = "Off", activeForSPTS = false, detail = "Empty autostart.json" }
    end
    local okDec, data = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(data) ~= "table" then
        return { mode = "Off", activeForSPTS = false, detail = "Invalid autostart.json" }
    end
    local modeStr = tostring(data.mode or "")
    local modeLower = string.lower(modeStr)
    local enabled = data.enabled ~= false
    local pid = tonumber(data.placeId) or 0
    if not enabled or modeLower == "off" or modeLower == "none" or modeLower == "" then
        return { mode = "Off", activeForSPTS = false, detail = "Disabled" }
    end
    if modeLower == "all" or modeLower == "all games" then
        return { mode = "All Games", activeForSPTS = true, detail = "Active for All Games" }
    end
    if pid == game.PlaceId then
        return { mode = "SPTS", activeForSPTS = true, detail = "Active for SPTS (" .. tostring(pid) .. ")" }
    end
    return {
        mode = "Other (" .. tostring(pid) .. ")",
        activeForSPTS = false,
        detail = "Bound to PlaceId " .. tostring(pid),
    }
end

function State.setAutoStart(mode)
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end
    if type(makefolder) == "function" then
        pcall(makefolder, "GenesisHub")
    end
    local payload
    if mode == "All Games" then
        payload = { enabled = true, mode = "All Games", placeId = 0 }
    elseif mode == "This Game" or mode == "SPTS" then
        payload = { enabled = true, mode = "This Game", placeId = game.PlaceId }
    else
        payload = { enabled = false, mode = "Off", placeId = 0 }
    end
    local okEnc, encoded = pcall(function()
        return HttpService:JSONEncode(payload)
    end)
    if not okEnc or type(encoded) ~= "string" then
        return false, "JSON encode failed"
    end
    local okWrite, err = pcall(writefile, AUTOSTART_PATH, encoded)
    return okWrite, err
end

function State.getSquadPointsInfo()
    local data = State.getClientData()
    local aliveSec = tonumber(type(data) == "table" and data.AliveTime or 0) or 0
    local gangVal = type(data) == "table" and (data.Gang or data.Squad) or nil
    local gangName = "None"
    local inSquad = false
    if type(gangVal) == "string" and #gangVal > 0 and string.lower(gangVal) ~= "none" then
        gangName = gangVal
        inSquad = true
    elseif type(gangVal) == "table" then
        local name = gangVal.Name or gangVal.GangName or gangVal.Tag
        if type(name) == "string" and #name > 0 then
            gangName = name
            inSquad = true
        end
    end
    return {
        inSquad = inSquad,
        gangName = gangName,
        aliveSec = aliveSec,
    }
end

local function resolveRankInfoTable()
    if type(cachedRankInfo) == "table" then
        return cachedRankInfo
    end
    local ok, tbl = pcall(function()
        local ps = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
        local ls = ps and ps:FindFirstChild("LocalScript")
        local rcMod = (ls and ls:FindFirstChild("ClientRemoteController_Module"))
            or (ps and ps:FindFirstChild("ClientRemoteController_Module", true))
        if not rcMod then
            return nil
        end
        local rc = require(rcMod)
        if type(rc) == "table" then
            if type(rc.DataStorage) == "table" and type(rc.DataStorage.Rank_INFO) == "table" then
                return rc.DataStorage.Rank_INFO
            end
            if type(rc.Rank_INFO) == "table" then
                return rc.Rank_INFO
            end
        end
        return nil
    end)
    if ok and type(tbl) == "table" then
        cachedRankInfo = tbl
        return tbl
    end
    return nil
end

function State.getRankNumber()
    local data = State.getClientData()
    if type(data) == "table" then
        return tonumber(data.Rank) or 0
    end
    return 0
end

function State.getRankName()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return "Unknown"
    end
    local rawRank = data.Rank
    local rankNum = tonumber(rawRank)
    local rankInfo = resolveRankInfoTable()
    if rankNum and type(rankInfo) == "table" then
        local entry = rankInfo[rankNum] or rankInfo[tostring(rankNum)]
        if type(entry) == "table" and entry.Nickname and tostring(entry.Nickname) ~= "" then
            return tostring(entry.Nickname)
        end
    end
    if type(rawRank) == "string" and #rawRank > 0 then
        return rawRank
    end
    if rankNum then
        return "Rank #" .. tostring(rankNum)
    end
    return "Innocent"
end

function State.getNextRankReqs()
    local rankNum = State.getRankNumber()
    local nextNum = rankNum + 1
    local rankInfo = resolveRankInfoTable()
    if type(rankInfo) ~= "table" then
        return nil
    end
    local entry = rankInfo[nextNum] or rankInfo[tostring(nextNum)]
    if type(entry) ~= "table" then
        return nil
    end
    return {
        nextRankNum = nextNum,
        nickname = tostring(entry.Nickname or ("Rank #" .. tostring(nextNum))),
        req = entry.Req or entry,
        raw = entry,
    }
end

function State.getMultiplier(statCode)
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 1
    end
    local key = tostring(statCode) .. "Multiplier"
    local inv = type(data.Inventory) == "table" and data.Inventory or nil
    if inv and inv[key] ~= nil then
        return tonumber(inv[key]) or 1
    end
    if data[key] ~= nil then
        return tonumber(data[key]) or 1
    end
    return 1
end

function State.computeETA(currentVal, targetVal, ratePerHour)
    local cur = tonumber(currentVal) or 0
    local tgt = tonumber(targetVal) or 0
    if tgt <= 0 or cur >= tgt then
        return "Done"
    end
    local rate = tonumber(ratePerHour) or 0
    if rate <= 0 then
        return "Calculating..."
    end
    local remHours = (tgt - cur) / rate
    local totalMin = math.floor((remHours * 60) + 0.5)
    if totalMin < 1 then
        return "<1m"
    end
    if totalMin < 60 then
        return string.format("~%dm", totalMin)
    end
    local hours = math.floor(totalMin / 60)
    local mins = totalMin % 60
    if hours < 24 then
        return string.format("~%dh %dm", hours, mins)
    end
    local days = math.floor(hours / 24)
    local remH = hours % 24
    return string.format("~%dd %dh", days, remH)
end

function State.getStat(key)
    local data = State.getClientData()
    if data then
        if key == "FS" then
            return tonumber(data.FistStrength) or 0
        elseif key == "BT" then
            return tonumber(data.BodyToughness) or 0
        elseif key == "PP" then
            return tonumber(data.PsychicPower) or 0
        elseif key == "MS" then
            return tonumber(data.MovementSpeed) or 0
        elseif key == "JF" then
            return tonumber(data.JumpForce) or 0
        elseif key == "TP" then
            local tp = tonumber(data.TotalPower)
            if tp and tp > 0 then
                return tp
            end
            return (tonumber(data.FistStrength) or 0)
                + (tonumber(data.BodyToughness) or 0)
                + (tonumber(data.PsychicPower) or 0)
                + (tonumber(data.MovementSpeed) or 0)
                + (tonumber(data.JumpForce) or 0)
        elseif key == "Tokens" then
            local rawTok = data.Token
            if rawTok == nil then
                rawTok = data.Tokens
            end
            if rawTok ~= nil then
                return tonumber(rawTok) or 0
            end
            local fb = readGuiFallback()
            return tonumber(fb.Tokens) or 0
        elseif key == "Shards" then
            local items = data.Items
            if type(items) == "table" then
                local sh = items.Shard or items.Shards
                if type(sh) == "number" then
                    return sh
                elseif type(sh) == "table" then
                    return tonumber(sh.Amount or sh.Count or sh.Value) or 0
                end
            end
            return tonumber(data.Shards) or 0
        elseif key == "MainQuestNo" then
            local qd = data.QuestData
            local mq = type(qd) == "table" and qd.MainQuest or nil
            return (type(mq) == "table" and tonumber(mq.No)) or 0
        elseif key == "Rank" then
            return State.getRankName()
        elseif key == "AliveTime" then
            return tonumber(data.AliveTime) or 0
        elseif key == "Reputation" then
            local rep = tonumber(data.Reputation)
            if rep ~= nil then
                return rep
            end
            local okAttr, attr = pcall(function()
                return LocalPlayer and LocalPlayer:GetAttribute("Reputation")
            end)
            return (okAttr and tonumber(attr)) or 0
        elseif key == "Status" then
            if type(data.Status) == "string" and #data.Status > 0 then
                return data.Status
            end
            local ls = LocalPlayer and LocalPlayer:FindFirstChild("leaderstats")
            local st = ls and ls:FindFirstChild("Status")
            return (st and tostring(st.Value)) or "Innocent"
        elseif key == "HeroKilled" then
            return tonumber(data.HeroKilled or data.HerosKilled) or 0
        elseif key == "VillainKilled" then
            return tonumber(data.VillainKilled or data.VillainsKilled) or 0
        elseif key == "InnocentKilled" then
            return tonumber(data.InnocentKilled or data.InnocentsKilled) or 0
        end
    end

    local fb = readGuiFallback()
    if key == "TP" then
        return (fb.FS or 0) + (fb.BT or 0) + (fb.PP or 0) + (fb.MS or 0) + (fb.JF or 0)
    elseif key == "Rank" then
        return "Unknown"
    elseif key == "Status" then
        return "Innocent"
    end
    return tonumber(fb[key]) or 0
end

function State.getAllStats()
    return {
        FS = State.getStat("FS"),
        BT = State.getStat("BT"),
        PP = State.getStat("PP"),
        MS = State.getStat("MS"),
        JF = State.getStat("JF"),
        TP = State.getStat("TP"),
        Tokens = State.getStat("Tokens"),
        Shards = State.getStat("Shards"),
        MainQuestNo = State.getStat("MainQuestNo"),
        Rank = State.getStat("Rank"),
        AliveTime = State.getStat("AliveTime"),
        Reputation = State.getStat("Reputation"),
        Status = State.getStat("Status"),
        HeroKilled = State.getStat("HeroKilled"),
        VillainKilled = State.getStat("VillainKilled"),
        InnocentKilled = State.getStat("InnocentKilled"),
    }
end

-- --- Remote Wrapper ---
function State.getRemote()
    if cachedRemote and cachedRemote.Parent then
        return cachedRemote
    end
    cachedRemote = ReplicatedStorage:FindFirstChild("RemoteEvent")
    return cachedRemote
end

function State.fireRemote(payload)
    local remote = State.getRemote()
    if not remote then
        return false, "RemoteEvent not found"
    end
    local ok, err = pcall(function()
        remote:FireServer(payload)
    end)
    if ok then
        State.remoteCount = State.remoteCount + 1
    end
    return ok, err
end

function State.fireRemoteThrottled(key, minIntervalSec, payload)
    local throttleKey = tostring(key or "default")
    local interval = tonumber(minIntervalSec) or 1.0
    local now = os.clock()
    local lastAt = remoteCooldowns[throttleKey] or 0
    if (now - lastAt) < interval then
        return false, "throttled"
    end
    local ok, err = State.fireRemote(payload)
    if ok then
        remoteCooldowns[throttleKey] = now
    end
    return ok, err
end

function State.requestDataRefresh()
    State.fireRemote({ "RequestTrainingData" })
    State.fireRemote({ "RequestQuestInfo" })
    State.fireRemote({ "InvRequest", "Full" })
    State.fireRemote({ "ShopRequest", "Full" })
end

-- --- Status & Telemetry ---
function State.setPaused(val)
    State.paused = val == true
    if State.paused then
        State.doing = "Paused"
    end
end

function State.setUpdateGuardPaused(flag, info)
    State.updateGuardPaused = (flag == true)
    State.updateGuardInfo = info
    if State.updateGuardPaused then
        State.setPaused(true)
        State.setDoing("Paused: Game Updated", "UpdateGuard")
    end
end

function State.setDoing(text, mode)
    State.doing = tostring(text or "Idle")
    if mode then
        State.activeMode = tostring(mode)
    end
end

function State.setActiveTrainStats(primaryStat, dualStat)
    State.activeTrainStat = (type(primaryStat) == "string" and #primaryStat > 0) and primaryStat or nil
    State.activeTrainDualStat = (type(dualStat) == "string" and #dualStat > 0) and dualStat or nil
end

function State.setCurrentZone(label)
    State.currentZone = tostring(label or "None")
end

function State.setCombatTarget(label)
    State.combatTarget = tostring(label or "None")
end

function State.setFarmAnchor(cframe, mode, toolName, zoneLabel)
    State.lastFarmAnchor = {
        cframe = cframe,
        mode = mode,
        toolName = toolName,
        zoneLabel = zoneLabel,
        updatedAt = os.clock(),
    }
end

function State.recordKill()
    State.mobKills = State.mobKills + 1
end

function State.recordRepKill()
    State.repKills = State.repKills + 1
end

function State.recordProxDodge()
    State.proxDodgeCount = State.proxDodgeCount + 1
end

function State.recordUiDodge()
    State.uiDodgeCount = State.uiDodgeCount + 1
end

function State.recordMobDodge()
    State.mobDodgeCount = State.mobDodgeCount + 1
end

function State.recordDeath(isDeathTrain)
    State.deaths = State.deaths + 1
    if not isDeathTrain then
        State.griefDeaths = State.griefDeaths + 1
        table.insert(deathTimestamps, os.clock())
        if #deathTimestamps > 25 then
            table.remove(deathTimestamps, 1)
        end
    end
end

function State.getRecentGriefDeaths(windowSec)
    local cutoff = os.clock() - (tonumber(windowSec) or 120)
    local count = 0
    for i = #deathTimestamps, 1, -1 do
        if deathTimestamps[i] >= cutoff then
            count = count + 1
        else
            break
        end
    end
    return count
end

function State.captureBaseline()
    State.startedAt = os.clock()
    State.baseline = State.getAllStats()
end

function State.getSessionRates()
    local nowStats = State.getAllStats()
    if not State.baseline then
        State.baseline = nowStats
        State.startedAt = os.clock()
    end
    local elapsedSec = math.max(1, os.clock() - State.startedAt)
    local hours = elapsedSec / 3600
    local function rate(k)
        local diff = (tonumber(nowStats[k]) or 0) - (tonumber(State.baseline[k]) or 0)
        if diff < 0 then
            return 0
        end
        return diff / hours
    end
    return {
        elapsedSec = elapsedSec,
        FS = rate("FS"),
        BT = rate("BT"),
        PP = rate("PP"),
        MS = rate("MS"),
        JF = rate("JF"),
        Tokens = rate("Tokens"),
        Shards = rate("Shards"),
        Kills = State.mobKills / hours,
    }
end

function State.isFriendCached(plr, defaultWhilePending)
    if not plr or not LocalPlayer then
        return false
    end
    if plr == LocalPlayer then
        return true
    end
    local uid = plr.UserId
    if friendCache[uid] ~= nil then
        return friendCache[uid]
    end
    if not friendPending[uid] and os.clock() >= (friendRetryAt[uid] or 0) then
        friendPending[uid] = true
        task.spawn(function()
            local ok, res = pcall(function()
                return LocalPlayer:IsFriendsWith(uid)
            end)
            if ok then
                friendCache[uid] = (res == true)
            else
                friendRetryAt[uid] = os.clock() + 15.0
            end
            friendPending[uid] = nil
        end)
    end
    return defaultWhilePending == true
end

-- --- Character Death Tracking ---
local function bindCharacter(char)
    if not char then
        return
    end
    if activeDiedConn then
        pcall(function()
            activeDiedConn:Disconnect()
        end)
        activeDiedConn = nil
    end
    State.isDead = false
    task.spawn(function()
        local hum = char:WaitForChild("Humanoid", 8)
        if not hum or not State.running or (LocalPlayer and LocalPlayer.Character ~= char) then
            return
        end
        if activeDiedConn then
            pcall(function()
                activeDiedConn:Disconnect()
            end)
            activeDiedConn = nil
        end
        if hum.Health <= 0 then
            State.isDead = true
        end
        activeDiedConn = hum.Died:Connect(function()
            State.isDead = true
        end)
    end)
end

-- --- Lifecycle ---
function State.init()
    State.running = true
    State.paused = false
    State.activeTrainStat = nil
    State.activeTrainDualStat = nil
    State.isDead = false
    State.isEvading = false
    State.isCombatEngaged = false
    State.isCombatRetreating = false
    State.isUltraInstinctDodging = false
    State.isDumbbellMobSync = false
    State.isCounterAttacking = false
    State.combatStance = "Idle"
    State.isBtDamaging = false
    State.isSoulAttacking = false
    State.isQuestTalking = false
    State.lastSelfProjectileAt = 0
    State.mobKills = 0
    State.repKills = 0
    State.counterKills = 0
    State.deaths = 0
    State.griefDeaths = 0
    State.proxDodgeCount = 0
    State.uiDodgeCount = 0
    State.mobDodgeCount = 0
    State.loadVisitedServers()
    deathTimestamps = {}
    remoteCooldowns = {}
    friendCache = {}
    friendPending = {}
    friendRetryAt = {}
    State.captureBaseline()

    for _, plr in ipairs(Players:GetPlayers()) do
        State.isFriendCached(plr, false)
    end
    local plrAddedConn = Players.PlayerAdded:Connect(function(plr)
        State.isFriendCached(plr, false)
    end)
    table.insert(connections, plrAddedConn)

    if LocalPlayer then
        if LocalPlayer.Character then
            bindCharacter(LocalPlayer.Character)
        end
        local conn = LocalPlayer.CharacterAdded:Connect(function(char)
            bindCharacter(char)
        end)
        table.insert(connections, conn)
        local remConn = LocalPlayer.CharacterRemoving:Connect(function()
            State.isDead = true
        end)
        table.insert(connections, remConn)
    end
end

function State.destroy()
    State.running = false
    State.activeTrainStat = nil
    State.activeTrainDualStat = nil
    State.isCombatEngaged = false
    State.isDumbbellMobSync = false
    State.isCounterAttacking = false
    State.combatStance = "Idle"
    State.isSoulAttacking = false
    State.isQuestTalking = false
    if activeDiedConn then
        pcall(function()
            activeDiedConn:Disconnect()
        end)
        activeDiedConn = nil
    end
    for _, conn in ipairs(connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    connections = {}
    remoteCooldowns = {}
    friendCache = {}
    friendPending = {}
    friendRetryAt = {}
end

return State
