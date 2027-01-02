-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer

-- --- Module ---
local ServerHopService = {}
local ctx = nil
local tsState = nil

local badServerState = {
    path = "GenesisHub/recent_bad_servers.json",
    loaded = false,
    entries = {},
    yieldMem = {
        path = "GenesisHub/cache/server_yield_memory.json",
        loaded = false,
        entries = {},
        sessionStartAt = 0,
        sessionStartShards = 0,
        sessionStartKills = 0,
        sessionStartGrief = 0,
        sessionStartDodges = 0,
        combatActiveSec = 0,
        trainActiveSec = 0,
        lastModeTickAt = 0,
        lastFlushAt = 0,
        saveInFlight = false,
    },
}
local privateServerState = {
    path = "GenesisHub/private_server.json",
    rejoinAttempted = false,
    lastFortressAt = 0,
    lastSavedCode = "",
    cachedInfo = nil,
    cachedAt = 0,
    pvpOffFired = false,
}
local isHopping = false
local hopShieldUntil = 0
local highPopPoolState = {
    path = "GenesisHub/cache/high_pop_pool.json",
    dryPath = "GenesisHub/cache/dry_servers.json",
    hotspotPath = "GenesisHub/cache/villain_hotspots.json",
    ttlSec = 300,
    dryTtlSec = 900,
    hotspotTtlSec = 2700,
    maxSave = 40,
    dryLoaded = false,
    dryServers = {},
    hotspotLoaded = false,
    hotspots = {},
    recentHopTimes = {},
    cachedRaw = nil,
    cachedExpiresAt = 0,
    cachedNextCursor = nil,
    cachedLoaded = false,
    cachedPoolSize = 0,
    cachedPoolSizeAt = 0,
}

ServerHopService.badServerState = badServerState
ServerHopService.privateServerState = privateServerState

function highPopPoolState.ensureDir()
    if type(makefolder) == "function" then
        if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
            makefolder("GenesisHub")
        end
        if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
            makefolder("GenesisHub/cache")
        end
    end
end

function highPopPoolState.ensureDryLoaded()
    if highPopPoolState.dryLoaded then
        return highPopPoolState.dryServers
    end
    highPopPoolState.dryLoaded = true
    local nowSec = os.time()
    local loaded = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, highPopPoolState.dryPath)
            if not okEx or not exists then
                return
            end
            local okRd, raw = pcall(readfile, highPopPoolState.dryPath)
            if not okRd or type(raw) ~= "string" or #raw == 0 then
                return
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if okDec and type(decoded) == "table" then
                for sid, exp in pairs(decoded) do
                    local expTs = tonumber(exp) or 0
                    if type(sid) == "string" and #sid > 0 and expTs > nowSec then
                        loaded[sid] = expTs
                    end
                end
            end
        end)
    end
    highPopPoolState.dryServers = loaded
    return loaded
end

function highPopPoolState.isDryServer(jobId)
    if type(jobId) ~= "string" or #jobId == 0 then
        return false
    end
    local dryMap = highPopPoolState.ensureDryLoaded()
    local exp = tonumber(dryMap[jobId]) or 0
    if exp <= 0 then
        return false
    end
    if os.time() >= exp then
        dryMap[jobId] = nil
        return false
    end
    return true
end

function highPopPoolState.ensureHotspotsLoaded()
    if highPopPoolState.hotspotLoaded then
        return highPopPoolState.hotspots
    end
    highPopPoolState.hotspotLoaded = true
    local nowSec = os.time()
    local loaded = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, highPopPoolState.hotspotPath)
            if not okEx or not exists then
                return
            end
            local okRd, raw = pcall(readfile, highPopPoolState.hotspotPath)
            if not okRd or type(raw) ~= "string" or #raw == 0 then
                return
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if okDec and type(decoded) == "table" then
                for sid, row in pairs(decoded) do
                    local expTs = type(row) == "table" and (tonumber(row.expiresAt) or 0) or (tonumber(row) or 0)
                    if type(sid) == "string" and #sid > 0 and expTs > nowSec then
                        loaded[sid] = type(row) == "table" and row or { expiresAt = expTs, villainCount = 2 }
                    end
                end
            end
        end)
    end
    highPopPoolState.hotspots = loaded
    return loaded
end

function highPopPoolState.isHotspotServer(jobId)
    if type(jobId) ~= "string" or #jobId == 0 then
        return false
    end
    local map = highPopPoolState.ensureHotspotsLoaded()
    local row = map[jobId]
    local exp = type(row) == "table" and (tonumber(row.expiresAt) or 0) or 0
    if exp <= 0 then
        return false
    end
    if os.time() >= exp then
        map[jobId] = nil
        return false
    end
    return true
end

function ServerHopService.markServerVillainOutcome(jobId, engageableCount, killsInServer)
    if type(jobId) ~= "string" or #jobId == 0 then
        return false
    end
    local engageable = tonumber(engageableCount) or 0
    local kills = tonumber(killsInServer) or 0
    local nowSec = os.time()
    highPopPoolState.cachedPoolSizeAt = 0
    if kills <= 0 and engageable <= 0 then
        local dryMap = highPopPoolState.ensureDryLoaded()
        dryMap[jobId] = nowSec + highPopPoolState.dryTtlSec
        for sid, exp in pairs(dryMap) do
            if (tonumber(exp) or 0) <= nowSec then
                dryMap[sid] = nil
            end
        end
        State.markServerVisited(jobId)
        if type(writefile) == "function" then
            pcall(function()
                highPopPoolState.ensureDir()
                writefile(highPopPoolState.dryPath, HttpService:JSONEncode(dryMap))
            end)
        end
        local hsMap = highPopPoolState.ensureHotspotsLoaded()
        if hsMap[jobId] ~= nil then
            hsMap[jobId] = nil
            for sid, row in pairs(hsMap) do
                local exp = type(row) == "table" and (tonumber(row.expiresAt) or 0) or 0
                if exp <= nowSec then
                    hsMap[sid] = nil
                end
            end
            if type(writefile) == "function" then
                pcall(function()
                    highPopPoolState.ensureDir()
                    writefile(highPopPoolState.hotspotPath, HttpService:JSONEncode(hsMap))
                end)
            end
        end
        return true
    elseif kills >= 2 or engageable >= 2 then
        local map = highPopPoolState.ensureHotspotsLoaded()
        map[jobId] = {
            jobId = jobId,
            villainCount = math.max(kills, engageable),
            engageableCount = engageable,
            kills = kills,
            expiresAt = nowSec + highPopPoolState.hotspotTtlSec,
            updatedAt = nowSec,
        }
        for sid, row in pairs(map) do
            local exp = type(row) == "table" and (tonumber(row.expiresAt) or 0) or 0
            if exp <= nowSec then
                map[sid] = nil
            end
        end
        if type(writefile) == "function" then
            pcall(function()
                highPopPoolState.ensureDir()
                writefile(highPopPoolState.hotspotPath, HttpService:JSONEncode(map))
            end)
        end
        return true
    end
    return false
end

function ServerHopService.getRecentHopStreakCount(windowSec)
    local win = math.max(10, tonumber(windowSec) or 300)
    local nowSec = os.time()
    local cutoff = nowSec - win
    local count = 0
    local seen = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local histFile = "GenesisHub/diagnostics/rejoin_history.json"
            local okEx, exists = pcall(isfile, histFile)
            if not okEx or not exists then
                return
            end
            local okRd, raw = pcall(readfile, histFile)
            if not okRd or type(raw) ~= "string" or #raw == 0 then
                return
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if okDec and type(decoded) == "table" then
                for _, item in ipairs(decoded) do
                    if type(item) == "table" and tostring(item.source or "") == "SPTS_HOP" then
                        local ts = tonumber(item.timestamp) or 0
                        if ts >= cutoff then
                            local key = tostring(ts) .. "|" .. tostring(item.targetJobId or "")
                            if not seen[key] then
                                seen[key] = true
                                count = count + 1
                            end
                        end
                    end
                end
            end
        end)
    end
    local pruned = {}
    for _, rec in ipairs(highPopPoolState.recentHopTimes) do
        local ts = type(rec) == "table" and (tonumber(rec.ts) or 0) or (tonumber(rec) or 0)
        if ts >= cutoff then
            table.insert(pruned, rec)
            local key = tostring(ts) .. "|" .. tostring(type(rec) == "table" and rec.targetJobId or "")
            if not seen[key] then
                seen[key] = true
                count = count + 1
            end
        end
    end
    highPopPoolState.recentHopTimes = pruned
    return count
end

function highPopPoolState.save(servers, expiresAtOverride, nextCursorOverride)
    local clean = {}
    local limit = math.min(#servers, highPopPoolState.maxSave)
    for i = 1, limit do
        local srv = servers[i]
        if type(srv) == "table"
            and type(srv.id) == "string"
            and #srv.id > 0
            and (tonumber(srv.playing) or 0) >= 6
            and (tonumber(srv.badExpiresAt) or 0) <= 0
        then
            table.insert(clean, {
                id = srv.id,
                playing = tonumber(srv.playing) or 0,
                maxPlayers = tonumber(srv.maxPlayers) or 20,
                ping = tonumber(srv.ping) or 9999,
            })
        end
    end
    local expAt = tonumber(expiresAtOverride) or (os.time() + highPopPoolState.ttlSec)
    local nextCur = (type(nextCursorOverride) == "string" and #nextCursorOverride > 0) and nextCursorOverride or nil
    highPopPoolState.cachedLoaded = true
    highPopPoolState.cachedExpiresAt = expAt
    highPopPoolState.cachedRaw = (expAt > os.time()) and clean or nil
    highPopPoolState.cachedNextCursor = (expAt > os.time()) and nextCur or nil
    highPopPoolState.cachedPoolSizeAt = 0
    if type(writefile) ~= "function" then
        return false
    end
    local payload = {
        expiresAt = expAt,
        servers = clean,
        nextCursor = nextCur,
    }
    return pcall(function()
        highPopPoolState.ensureDir()
        writefile(highPopPoolState.path, HttpService:JSONEncode(payload))
    end)
end

function highPopPoolState.loadRaw()
    local nowSec = os.time()
    if highPopPoolState.cachedLoaded then
        if nowSec >= (tonumber(highPopPoolState.cachedExpiresAt) or 0) then
            highPopPoolState.cachedRaw = nil
            highPopPoolState.cachedNextCursor = nil
            return nil, nil
        end
        return highPopPoolState.cachedRaw, highPopPoolState.cachedExpiresAt, highPopPoolState.cachedNextCursor
    end
    highPopPoolState.cachedLoaded = true
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return nil, nil
    end
    local servers = nil
    local expiresAt = 0
    local nextCursor = nil
    pcall(function()
        local okEx, exists = pcall(isfile, highPopPoolState.path)
        if not okEx or not exists then
            return
        end
        local okRd, raw = pcall(readfile, highPopPoolState.path)
        if not okRd or type(raw) ~= "string" or #raw == 0 then
            return
        end
        local okDec, decoded = pcall(function()
            return HttpService:JSONDecode(raw)
        end)
        if okDec and type(decoded) == "table" then
            expiresAt = tonumber(decoded.expiresAt) or 0
            if nowSec < expiresAt and type(decoded.servers) == "table" then
                servers = decoded.servers
                if type(decoded.nextCursor) == "string" and #decoded.nextCursor > 0 then
                    nextCursor = decoded.nextCursor
                end
            end
        end
    end)
    if servers == nil or nowSec >= expiresAt then
        highPopPoolState.cachedRaw = nil
        highPopPoolState.cachedExpiresAt = 0
        highPopPoolState.cachedNextCursor = nil
        return nil, nil
    end
    highPopPoolState.cachedRaw = servers
    highPopPoolState.cachedExpiresAt = expiresAt
    highPopPoolState.cachedNextCursor = nextCursor
    return servers, expiresAt, nextCursor
end

function highPopPoolState.popServer(jobId)
    if type(jobId) ~= "string" or #jobId == 0 then
        return
    end
    local raw, expAt, nextCur = highPopPoolState.loadRaw()
    if type(raw) ~= "table" then
        return
    end
    local kept = {}
    local removed = false
    for _, srv in ipairs(raw) do
        if type(srv) == "table" and srv.id == jobId then
            removed = true
        else
            table.insert(kept, srv)
        end
    end
    if removed then
        highPopPoolState.save(kept, expAt, nextCur)
    end
end

function highPopPoolState.loadFiltered(visitedTtl, badMap)
    local raw, expiresAt, nextCursor = highPopPoolState.loadRaw()
    if type(raw) ~= "table" then
        return {}, 0, nil
    end
    local out = {}
    for _, srv in ipairs(raw) do
        local sid = type(srv) == "table" and srv.id or nil
        local playing = type(srv) == "table" and (tonumber(srv.playing) or 0) or 0
        if type(sid) == "string"
            and #sid > 0
            and sid ~= game.JobId
            and playing >= 6
            and not State.isServerVisited(sid, visitedTtl)
            and not highPopPoolState.isDryServer(sid)
            and (type(badMap) ~= "table" or not badMap[sid])
        then
            table.insert(out, {
                id = sid,
                playing = playing,
                maxPlayers = tonumber(srv.maxPlayers) or 20,
                ping = tonumber(srv.ping) or 9999,
                badExpiresAt = 0,
            })
        end
    end
    return out, expiresAt, nextCursor
end

function badServerState.getExpiryMap()
    if not badServerState.loaded then
        badServerState.loaded = true
        badServerState.entries = {}
        if type(isfile) == "function" and type(readfile) == "function" then
            pcall(function()
                local okEx, exists = pcall(isfile, badServerState.path)
                if okEx and exists then
                    local okRd, raw = pcall(readfile, badServerState.path)
                    if okRd and type(raw) == "string" and #raw > 0 then
                        local okDec, decoded = pcall(function()
                            return HttpService:JSONDecode(raw)
                        end)
                        if okDec and type(decoded) == "table" then
                            badServerState.entries = decoded
                        end
                    end
                end
            end)
        end
    end
    local nowSec = os.time()
    local map = {}
    for _, item in ipairs(badServerState.entries) do
        if type(item) == "table" and type(item.jobId) == "string" then
            local exp = tonumber(item.expiresAt) or 0
            if exp > nowSec then
                map[item.jobId] = exp
            end
        end
    end
    return map
end

function ServerHopService.getHighPopPoolSize()
    local nowClock = os.clock()
    if highPopPoolState.cachedPoolSizeAt > 0 and (nowClock - highPopPoolState.cachedPoolSizeAt) < 2.0 then
        return highPopPoolState.cachedPoolSize
    end
    local badMap = badServerState.getExpiryMap()
    local filtered = highPopPoolState.loadFiltered(900, badMap)
    local count = #filtered
    highPopPoolState.cachedPoolSize = count
    highPopPoolState.cachedPoolSizeAt = nowClock
    return count
end

function ServerHopService.clearHighPopPoolCache()
    return highPopPoolState.save({}, 0)
end

function ServerHopService.bind(newCtx)
    ctx = newCtx
    tsState = newCtx and newCtx.tsState or tsState
end

function ServerHopService.getHopState()
    return isHopping, hopShieldUntil
end

function ServerHopService.clearHopState()
    isHopping = false
    hopShieldUntil = 0
    State.isHopShieldActive = false
    highPopPoolState.cachedPoolSizeAt = 0
    if tsState then
        tsState.activeHopSafeZoneStage = false
    end
end

-- --- Server Scanner, Yield Memory & Private Server Fortress ---
local function appendHopHistory(entry)
    if type(entry) == "table" and tostring(entry.source or "") == "SPTS_HOP" then
        table.insert(highPopPoolState.recentHopTimes, {
            ts = entry.timestamp or os.time(),
            targetJobId = tostring(entry.targetJobId or ""),
        })
        while #highPopPoolState.recentHopTimes > 40 do
            table.remove(highPopPoolState.recentHopTimes, 1)
        end
    end
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        local diagDir = "GenesisHub/diagnostics"
        local histFile = diagDir .. "/rejoin_history.json"
        if type(makefolder) == "function" then
            if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                makefolder("GenesisHub")
            end
            if type(isfolder) ~= "function" or not isfolder(diagDir) then
                makefolder(diagDir)
            end
        end
        local list = {}
        if type(isfile) == "function" and type(readfile) == "function" then
            local okEx, exists = pcall(isfile, histFile)
            if okEx and exists then
                local okRd, raw = pcall(readfile, histFile)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        list = decoded
                    end
                end
            end
        end
        local record = type(entry) == "table" and entry or {}
        record.timestamp = record.timestamp or os.time()
        record.placeId = record.placeId or game.PlaceId
        record.jobId = record.jobId or game.JobId
        record.players = record.players or #Players:GetPlayers()
        table.insert(list, record)
        while #list > 20 do
            table.remove(list, 1)
        end
        writefile(histFile, HttpService:JSONEncode(list))
    end)
end

local function fetchPublicServersPage(cursor, sortOrder)
    local orderStr = (sortOrder == "Desc") and "Desc" or "Asc"
    local excludeFullParam = (orderStr == "Desc") and "&excludeFullGames=true" or ""
    local url = string.format(
        "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100%s%s",
        game.PlaceId,
        orderStr,
        excludeFullParam,
        cursor and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
    )
    local req = (syn and syn.request) or (http and http.request) or http_request or request
    for attempt = 1, 3 do
        local rawBody = nil
        local statusCode = 200
        if type(req) == "function" then
            local okReq, resp = pcall(req, {
                Url = url,
                Method = "GET",
                Timeout = 6,
            })
            if okReq and type(resp) == "table" then
                statusCode = tonumber(resp.StatusCode or resp.status) or 200
                rawBody = resp.Body or resp.body
            else
                statusCode = 0
            end
        else
            local okGet, body = pcall(function()
                return game:HttpGet(url)
            end)
            if okGet and type(body) == "string" then
                rawBody = body
            else
                statusCode = 0
            end
        end
        if statusCode == 200 and type(rawBody) == "string" and #rawBody > 0 then
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(rawBody)
            end)
            if okDec and type(decoded) == "table" then
                return decoded
            end
        end
        if attempt < 3 and (statusCode == 429 or statusCode == 0 or statusCode >= 500) then
            task.wait((attempt * 1.2) + (math.random() * 0.6))
        else
            break
        end
    end
    return nil
end

local function ensureHopInitFailedListener()
    if tsState.hopInitFailedConn then
        return
    end
    local okConn, conn = pcall(function()
        return TeleportService.TeleportInitFailed:Connect(function(_, result, errMsg)
            if (not tsState.activeHopCandidates or tsState.activeHopIndex <= 0) and not tsState.activeHopFallbackAttempted then
                return
            end
            if State.isDeltaKeyLocked() or (tsState.activeHopCreatedAt > 0 and (os.clock() - tsState.activeHopCreatedAt) > 15.0) then
                tsState.activeHopCandidates = nil
                tsState.activeHopIndex = 0
                tsState.activeHopCreatedAt = 0
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackUntil = 0
                tsState.activeHopFallbackJobId = ""
                tsState.activeHopSafeZoneStage = false
                hopShieldUntil = 0
                State.isHopShieldActive = false
                Watcher.recordAction("HOP", State.isDeltaKeyLocked() and "Aborted hop retry (Delta Key-Lock active)" or "Aborted stale hop retry (>15s TTL)")
                return
            end
            if tsState.activeHopFallbackAttempted then
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackUntil = 0
                tsState.activeHopFallbackJobId = ""
                tsState.activeHopCandidates = nil
                tsState.activeHopIndex = 0
                tsState.activeHopCreatedAt = 0
                tsState.activeHopSafeZoneStage = false
                hopShieldUntil = 0
                State.isHopShieldActive = false
                if ctx and ctx.survival and type(ctx.survival.resetProxDodgeOnHopFail) == "function" then
                    ctx.survival.resetProxDodgeOnHopFail()
                else
                    State.isProxDodgeActive = false
                end
                if not tsState.activeHopIsCrowd then
                    Watcher.recordAction("HOP", "Fallback hop failed, resuming farm")
                end
                return
            end
            local failedSrv = tsState.activeHopCandidates[tsState.activeHopIndex]
            if failedSrv and failedSrv.id then
                State.markServerVisited(failedSrv.id)
                highPopPoolState.popServer(failedSrv.id)
                Watcher.recordAction("HOP", "Teleport failed (" .. tostring(result) .. "), retrying next")
            end
            if tsState.activeHopIndex < math.min(#tsState.activeHopCandidates, 4) then
                tsState.activeHopIndex = tsState.activeHopIndex + 1
                local nextSrv = tsState.activeHopCandidates[tsState.activeHopIndex]
                if nextSrv and nextSrv.id then
                    State.markServerVisited(nextSrv.id)
                    hopShieldUntil = os.clock() + 6.0
                    State.isHopShieldActive = true
                    _G.GenesisIntentionalTeleportAt = os.clock()
                    pcall(function()
                        TeleportService:TeleportToPlaceInstance(game.PlaceId, nextSrv.id, LocalPlayer)
                    end)
                    return
                end
            end
            tsState.activeHopCandidates = nil
            tsState.activeHopIndex = 0
            tsState.activeHopCreatedAt = 0
            if (not tsState.activeHopIsCrowd) and (not tsState.activeHopPreferHighPop) then
                tsState.activeHopFallbackAttempted = true
                tsState.activeHopFallbackJobId = tostring(game.JobId or "")
                tsState.activeHopFallbackUntil = os.clock() + 6.0
                hopShieldUntil = os.clock() + 6.0
                State.isHopShieldActive = true
                _G.GenesisIntentionalTeleportAt = os.clock()
                Watcher.recordAction("HOP", "Candidates exhausted, trying random fallback Teleport")
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                return
            end
            tsState.activeHopPreferHighPop = false
            tsState.activeHopSafeZoneStage = false
            hopShieldUntil = 0
            State.isHopShieldActive = false
            if errMsg and #errMsg > 0 then
                Watcher.recordAction("HOP", "All hop candidates failed: " .. tostring(errMsg))
            end
        end)
    end)
    if okConn and conn then
        tsState.hopInitFailedConn = conn
    end
end

local function ensureBadServersLoaded()
    if badServerState.loaded then
        return badServerState.entries
    end
    badServerState.loaded = true
    badServerState.entries = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, badServerState.path)
            if okEx and exists then
                local okRd, raw = pcall(readfile, badServerState.path)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        badServerState.entries = decoded
                    end
                end
            end
        end)
    end
    return badServerState.entries
end

local function isBadServerReason(reason)
    local r = string.lower(tostring(reason or ""))
    return string.find(r, "witness", 1, true) ~= nil
        or string.find(r, "camp", 1, true) ~= nil
        or string.find(r, "threat", 1, true) ~= nil
        or string.find(r, "ui dodge", 1, true) ~= nil
        or string.find(r, "grief", 1, true) ~= nil
        or string.find(r, "nemesis", 1, true) ~= nil
        or string.find(r, "apex", 1, true) ~= nil
        or string.find(r, "chaser", 1, true) ~= nil
        or string.find(r, "predator", 1, true) ~= nil
        or string.find(r, "evade", 1, true) ~= nil
        or string.find(r, "admin", 1, true) ~= nil
        or string.find(r, "mod", 1, true) ~= nil
        or string.find(r, "stall", 1, true) ~= nil
        or string.find(r, "no targets", 1, true) ~= nil
        or string.find(r, "occupied", 1, true) ~= nil
        or string.find(r, "intrusion", 1, true) ~= nil
end

local function recordBadServer(jobId, reason)
    if type(jobId) ~= "string" or #jobId == 0 then
        return
    end
    local entries = ensureBadServersLoaded()
    local nowSec = os.time()
    local kept = {}
    for _, item in ipairs(entries) do
        if type(item) == "table" and item.jobId ~= jobId and (tonumber(item.expiresAt) or 0) > nowSec then
            table.insert(kept, item)
        end
    end
    table.insert(kept, {
        jobId = jobId,
        reason = tostring(reason or "bad"),
        expiresAt = nowSec + 900,
    })
    while #kept > 20 do
        table.remove(kept, 1)
    end
    badServerState.entries = kept
    highPopPoolState.cachedPoolSizeAt = 0
    if type(writefile) == "function" then
        pcall(function()
            if type(makefolder) == "function" and (type(isfolder) ~= "function" or not isfolder("GenesisHub")) then
                makefolder("GenesisHub")
            end
            writefile(badServerState.path, HttpService:JSONEncode(kept))
        end)
    end
end

local function getBadServerExpiryMap()
    return badServerState.getExpiryMap()
end

function badServerState.ensureYieldMemLoaded()
    local ym = badServerState.yieldMem
    if ym.loaded then
        return ym.entries
    end
    ym.loaded = true
    ym.entries = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, ym.path)
            if okEx and exists then
                local okRd, raw = pcall(readfile, ym.path)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        local nowSec = os.time()
                        for k, item in pairs(decoded) do
                            if type(item) == "table" then
                                local sid = tostring(item.jobId or k or "")
                                local exp = tonumber(item.expiresAt) or 0
                                if #sid > 0 and exp > nowSec then
                                    item.jobId = sid
                                    ym.entries[sid] = item
                                end
                            end
                        end
                    end
                end
            end
        end)
    end
    return ym.entries
end

function badServerState.saveYieldMem()
    local ym = badServerState.yieldMem
    local nowSec = os.time()
    local list = {}
    for sid, item in pairs(ym.entries) do
        if type(item) == "table" and (tonumber(item.expiresAt) or 0) > nowSec then
            item.jobId = tostring(item.jobId or sid)
            table.insert(list, item)
        end
    end
    if #list > 40 then
        table.sort(list, function(a, b)
            return (tonumber(a.expiresAt) or 0) > (tonumber(b.expiresAt) or 0)
        end)
        while #list > 40 do
            table.remove(list)
        end
    end
    local kept = {}
    for _, item in ipairs(list) do
        kept[item.jobId] = item
    end
    ym.entries = kept
    if type(writefile) == "function" then
        if ym.saveInFlight then
            return
        end
        ym.saveInFlight = true
        local snapshot = kept
        local outPath = ym.path
        task.spawn(function()
            pcall(function()
                if type(makefolder) == "function" then
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                        pcall(makefolder, "GenesisHub")
                    end
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                        pcall(makefolder, "GenesisHub/cache")
                    end
                end
                local okEnc, json = pcall(function()
                    return HttpService:JSONEncode(snapshot)
                end)
                if okEnc and type(json) == "string" then
                    local tmpPath = outPath .. ".tmp"
                    local okTmp = pcall(writefile, tmpPath, json)
                    pcall(writefile, outPath, json)
                    if okTmp and type(delfile) == "function" then
                        pcall(delfile, tmpPath)
                    end
                end
            end)
            ym.saveInFlight = false
        end)
    end
end

function badServerState.flushCurrentServerYield(opts)
    local ym = badServerState.yieldMem
    local nowClock = os.clock()
    local isDeparture = type(opts) == "table" and opts.isHopDeparture == true
    if ym.sessionStartAt <= 0 then
        ym.sessionStartAt = nowClock
        ym.sessionStartShards = tonumber(State.getStat("Shards")) or 0
        ym.sessionStartKills = tonumber(State.mobKills) or 0
        ym.sessionStartGrief = tonumber(State.griefDeaths) or 0
        ym.sessionStartDodges = (tonumber(State.proxDodgeCount) or 0) + (tonumber(State.uiDodgeCount) or 0)
        ym.combatActiveSec = 0
        ym.trainActiveSec = 0
        ym.lastModeTickAt = nowClock
        if not isDeparture then
            return false
        end
    end
    local dtMode = math.clamp(nowClock - (ym.lastModeTickAt > 0 and ym.lastModeTickAt or nowClock), 0, 15)
    ym.lastModeTickAt = nowClock
    if dtMode > 0 then
        if State.isCombatEngaged == true or State.activeMode == "Combat" or State.isDumbbellMobSync == true then
            ym.combatActiveSec = (tonumber(ym.combatActiveSec) or 0) + dtMode
        elseif State.activeTrainStat ~= nil or string.sub(tostring(State.activeMode or ""), 1, 5) == "Train" then
            ym.trainActiveSec = (tonumber(ym.trainActiveSec) or 0) + dtMode
        end
    end
    local durationSec = math.max(0, nowClock - ym.sessionStartAt)
    if not isDeparture then
        if durationSec < 120 then
            return false
        end
        if ym.lastFlushAt > 0 and (nowClock - ym.lastFlushAt) < 120 then
            return false
        end
    end
    local jobId = tostring(game.JobId or "")
    if #jobId == 0 then
        return false
    end
    badServerState.ensureYieldMemLoaded()
    local curShards = tonumber(State.getStat("Shards")) or 0
    local curKills = tonumber(State.mobKills) or 0
    local curGrief = tonumber(State.griefDeaths) or 0
    local curDodges = (tonumber(State.proxDodgeCount) or 0) + (tonumber(State.uiDodgeCount) or 0)
    local dShards = math.max(0, curShards - (tonumber(ym.sessionStartShards) or 0))
    local dKills = math.max(0, curKills - (tonumber(ym.sessionStartKills) or 0))
    local dGrief = math.max(0, curGrief - (tonumber(ym.sessionStartGrief) or 0))
    local dDodges = math.max(0, curDodges - (tonumber(ym.sessionStartDodges) or 0))
    local hours = math.max(1 / 3600, durationSec / 3600)
    local shardsPerHr = math.floor((dShards / hours) * 10) / 10
    local killsPerHr = math.floor((dKills / hours) * 10) / 10
    local prev = ym.entries[jobId]
    local prevHops = (type(prev) == "table" and tonumber(prev.hopCount)) or 0
    local prevGrief = (type(prev) == "table" and tonumber(prev.griefCount)) or 0
    local prevDodges = (type(prev) == "table" and tonumber(prev.dodgeCount)) or 0
    local combatSec = math.floor(tonumber(ym.combatActiveSec) or 0)
    local trainSec = math.floor(tonumber(ym.trainActiveSec) or 0)
    local srvMode = (combatSec >= trainSec and combatSec >= 60) and "combat" or "train"
    if (shardsPerHr > 0 or killsPerHr > 0) and combatSec == 0 and trainSec == 0 then
        srvMode = "combat"
    end
    local nowSec = os.time()
    ym.entries[jobId] = {
        jobId = jobId,
        mode = srvMode,
        combatActiveSec = combatSec,
        trainActiveSec = trainSec,
        dodgeCount = math.max(prevDodges, dDodges),
        shardsPerHr = shardsPerHr,
        killsPerHr = killsPerHr,
        durationSec = math.floor(durationSec),
        griefCount = math.max(prevGrief, dGrief),
        hopCount = isDeparture and (prevHops + 1) or prevHops,
        expiresAt = nowSec + 86400,
    }
    ym.lastFlushAt = nowClock
    badServerState.saveYieldMem()
    return true
end

function ServerHopService.computeServerCandidateScore(srv, yieldMemMap, nowSec)
    local playing = tonumber(srv and srv.playing) or 0
    local rawPing = tonumber(srv and srv.ping) or 600
    local score = (playing * 100) + (math.min(rawPing, 600) * 0.5) + (rawPing > 250 and 400 or 0)
    local nowTs = tonumber(nowSec) or os.time()
    if Config.get("surv_hop_yield_memory") ~= false
        and type(yieldMemMap) == "table"
        and type(srv) == "table"
        and srv.id ~= nil
    then
        local m = yieldMemMap[srv.id]
        if type(m) == "table" and (tonumber(m.expiresAt) or 0) > nowTs then
            local griefCount = tonumber(m.griefCount) or 0
            local hopCount = tonumber(m.hopCount) or 0
            local dodgeCount = tonumber(m.dodgeCount) or 0
            local durSec = tonumber(m.durationSec) or 0
            local shardsHr = tonumber(m.shardsPerHr) or 0
            local killsHr = tonumber(m.killsPerHr) or 0
            local mMode = tostring(m.mode or "")
            if mMode ~= "train" and mMode ~= "combat" then
                mMode = (shardsHr > 0 or killsHr > 0) and "combat" or "legacy"
            end
            if griefCount > 0 then
                score = score + 500
            elseif mMode == "train" then
                if hopCount >= 2 or dodgeCount >= 2 then
                    score = score + 350
                elseif durSec >= 300 and dodgeCount == 0 then
                    score = score - math.min(180, math.floor(durSec / 60) * 8)
                end
            elseif hopCount >= 2 or (durSec >= 300 and shardsHr <= 0 and killsHr <= 0) then
                score = score + 350
            elseif durSec >= 300 and (shardsHr > 0 or killsHr >= 1000) then
                score = score - math.min(220, math.floor(durSec / 60) * 10)
            end
        end
    end
    return score
end

function ServerHopService.computeHighPopServerScore(srv)
    local playing = tonumber(srv and srv.playing) or 0
    local maxP = math.max(1, tonumber(srv and srv.maxPlayers) or 20)
    local ping = tonumber(srv and srv.ping) or 600
    local openSlots = maxP - playing
    if playing < 6 or openSlots <= 0 then
        return -10000
    end
    local fillRatio = playing / maxP
    local score = playing * 85
    if openSlots >= 2 and fillRatio >= 0.70 and fillRatio <= 0.90 then
        score = score + 220
    elseif openSlots == 1 then
        score = score - 90
    end
    if playing >= 12 and playing <= 19 and openSlots >= 2 then
        score = score + 140
    end
    if srv and type(srv.id) == "string" and highPopPoolState.isHotspotServer(srv.id) then
        score = score + 160
    end
    local pingPenalty = math.min(180, math.max(0, ping - 120) * 0.6)
    return score - pingPenalty
end

function ServerHopService.getServerYieldMemorySummary()
    local entries = badServerState.ensureYieldMemLoaded()
    local nowSec = os.time()
    local trackedCount = 0
    local goodCount = 0
    local penalizedCount = 0
    for _, m in pairs(entries) do
        if type(m) == "table" and (tonumber(m.expiresAt) or 0) > nowSec then
            trackedCount = trackedCount + 1
            local griefCount = tonumber(m.griefCount) or 0
            local hopCount = tonumber(m.hopCount) or 0
            local dodgeCount = tonumber(m.dodgeCount) or 0
            local durSec = tonumber(m.durationSec) or 0
            local shardsHr = tonumber(m.shardsPerHr) or 0
            local killsHr = tonumber(m.killsPerHr) or 0
            local mMode = tostring(m.mode or "")
            if mMode ~= "train" and mMode ~= "combat" then
                mMode = (shardsHr > 0 or killsHr > 0) and "combat" or "legacy"
            end
            if griefCount > 0 then
                penalizedCount = penalizedCount + 1
            elseif mMode == "train" then
                if hopCount >= 2 or dodgeCount >= 2 then
                    penalizedCount = penalizedCount + 1
                elseif durSec >= 300 and dodgeCount == 0 then
                    goodCount = goodCount + 1
                end
            elseif hopCount >= 2 or (durSec >= 300 and shardsHr <= 0 and killsHr <= 0) then
                penalizedCount = penalizedCount + 1
            elseif durSec >= 300 and (shardsHr > 0 or killsHr >= 1000) then
                goodCount = goodCount + 1
            end
        end
    end
    local ym = badServerState.yieldMem
    local curDur = (ym.sessionStartAt > 0) and math.floor(math.max(0, os.clock() - ym.sessionStartAt)) or 0
    return {
        trackedCount = trackedCount,
        goodCount = goodCount,
        penalizedCount = penalizedCount,
        currentDurationSec = curDur,
    }
end

local function readSavedPrivateServer()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return nil
    end
    local ok, res = pcall(function()
        local okEx, exists = pcall(isfile, privateServerState.path)
        if not okEx or not exists then
            return nil
        end
        local raw = readfile(privateServerState.path)
        if type(raw) ~= "string" or #raw == 0 then
            return nil
        end
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) == "table" and type(decoded.JoinCode) == "string" and #decoded.JoinCode > 0 then
            return decoded
        end
        return nil
    end)
    return ok and res or nil
end

local function savePrivateServerCode(code)
    if type(code) ~= "string" or #code == 0 or code == privateServerState.lastSavedCode then
        return
    end
    privateServerState.lastSavedCode = code
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        if type(makefolder) == "function" and (type(isfolder) ~= "function" or not isfolder("GenesisHub")) then
            makefolder("GenesisHub")
        end
        writefile(privateServerState.path, HttpService:JSONEncode({
            JoinCode = code,
            savedAt = os.time(),
        }))
    end)
end

function ServerHopService.getPrivateServerInfo(forceRefresh)
    local now = os.clock()
    if (not forceRefresh) and privateServerState.cachedInfo and (now - privateServerState.cachedAt) < 5.0 then
        return privateServerState.cachedInfo
    end
    local info = {
        hasData = false,
        isReserved = false,
        serverType = "Public",
        joinCode = "",
        hostId = 0,
        isLocked = false,
        isOwner = (LocalPlayer and LocalPlayer:GetAttribute("ServerOwner") == true) or false,
    }
    local prevId = nil
    local getId = getthreadidentity or getidentity or (syn and syn.get_thread_identity)
    local setId = setthreadidentity or setidentity or (syn and syn.set_thread_identity)
    if type(getId) == "function" then
        local okId, idVal = pcall(getId)
        if okId and type(idVal) == "number" then
            prevId = idVal
        end
    end
    pcall(function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        local modInst = mods and mods:FindFirstChild("PrivateServer_Module") or nil
        if modInst and modInst:IsA("ModuleScript") then
                local okReq, psMod = pcall(require, modInst)
                if okReq and type(psMod) == "table" and type(psMod.VipServer_Data) == "table" then
                    local vip = psMod.VipServer_Data
                    info.hasData = true
                    info.serverType = tostring(vip.ServerType or "Public")
                    info.isReserved = info.serverType == "Reserved"
                    info.joinCode = type(vip.JoinCode) == "string" and vip.JoinCode or (vip.JoinCode ~= nil and tostring(vip.JoinCode) or "")
                    info.hostId = tonumber(vip.HostId) or 0
                    info.isLocked = vip.IsLocked == true
                end
        end
    end)
    if prevId ~= nil and type(setId) == "function" then
        pcall(setId, prevId)
    end
    if info.isReserved and #info.joinCode > 0 then
        savePrivateServerCode(info.joinCode)
    end
    privateServerState.cachedInfo = info
    privateServerState.cachedAt = now
    return info
end

function ServerHopService.activatePrivateFortress()
    local info = ServerHopService.getPrivateServerInfo(true)
    local isServerOwner = info.isOwner or (LocalPlayer and LocalPlayer:GetAttribute("ServerOwner") == true)
    if not info.isReserved or not isServerOwner then
        return false, "not_reserved_owner"
    end
    local actions = 0
    if not info.isLocked then
        if State.fireRemote({ "PrivateServerRequest", "ToggleLock", nil }) then
            actions = actions + 1
        end
    end
    if Config.get("surv_private_pvp_off") ~= false then
        if State.fireRemote({ "TogglePVP_Request", false }) then
            privateServerState.pvpOffFired = true
            actions = actions + 1
        end
    end
    privateServerState.lastFortressAt = os.clock()
    Watcher.recordAction("PRIVATE", string.format("Private Fortress activated (code=%s, locked=%s)", info.joinCode, tostring(info.isLocked or actions > 0)))
    return true, info
end

local function stepPrivateServerFortress()
    local info = ServerHopService.getPrivateServerInfo()
    if info.isReserved then
        local isServerOwner = info.isOwner or (LocalPlayer and LocalPlayer:GetAttribute("ServerOwner") == true)
        if isServerOwner and Config.get("surv_private_pvp_off") ~= false and not privateServerState.pvpOffFired then
            if State.fireRemote({ "TogglePVP_Request", false }) then
                privateServerState.pvpOffFired = true
                Watcher.recordAction("PRIVATE", "Private Server PvP disabled (TogglePVP_Request=false)")
            end
        end
        if Config.get("surv_private_auto_fortress") == true and isServerOwner then
            local now = os.clock()
            if (not info.isLocked or privateServerState.lastFortressAt == 0) and (now - privateServerState.lastFortressAt) >= 30 then
                ServerHopService.activatePrivateFortress()
            end
        end
        return info
    end
    local fromTeleportBoot = (_G.GenesisWasTeleportBoot == true) or (_G.GenesisFromTeleport == true)
    if not privateServerState.rejoinAttempted
        and not State.isDeltaKeyLocked()
        and fromTeleportBoot
        and Config.get("surv_private_auto_rejoin") == true
        and State.isSaveLoaded()
        and (os.clock() - (tonumber(State.startedAt) or 0)) >= 6.0
        and (info.hasData == true or game.PrivateServerId == "")
    then
        privateServerState.rejoinAttempted = true
        local saved = readSavedPrivateServer()
        if saved then
            local ageSec = os.time() - (tonumber(saved.savedAt) or 0)
            if ageSec >= 0 and ageSec < 7200 and string.match(saved.JoinCode, "^[%w%-]+$") then
                _G.GenesisIntentionalTeleportAt = os.clock()
                State.fireRemote({ "PrivateServerRequest", "Join", saved.JoinCode })
                Watcher.recordAction("PRIVATE", "Auto-rejoining Reserved Private Server " .. saved.JoinCode)
                return info, true
            end
        end
    end
    return info, false
end


ServerHopService.stepPrivateServerFortress = stepPrivateServerFortress

-- --- Server Hop Execution ---
function ServerHopService.triggerServerHop(reason, opts)
    opts = type(opts) == "table" and opts or {}
    local label = tostring(reason or "Server Hop")
    local lowerLabel = string.lower(label)
    local isAdminHop = string.find(lowerLabel, "admin", 1, true) ~= nil
    local isEmergencyEscape = opts.emergency == true
        or isAdminHop
        or string.find(lowerLabel, "dodge", 1, true) ~= nil
        or string.find(lowerLabel, "nemesis", 1, true) ~= nil
        or string.find(lowerLabel, "apex", 1, true) ~= nil
        or string.find(lowerLabel, "predator", 1, true) ~= nil
        or string.find(lowerLabel, "intrusion", 1, true) ~= nil
        or string.find(lowerLabel, "desync", 1, true) ~= nil
    if (not isEmergencyEscape) and opts.forceBypassKeyLock ~= true and type(State.isUiHopHoldActive) == "function" and State.isUiHopHoldActive() == true then
        return false
    end
    local isManualHop = (opts.forceBypassKeyLock == true) or (string.find(lowerLabel, "manual", 1, true) ~= nil)
    if (not isAdminHop) and Config.get("surv_private_suppress_hops") == true then
        local psInfo = ServerHopService.getPrivateServerInfo()
        if psInfo.isReserved then
            Watcher.recordAction("HOP", "Suppressed in Reserved Private Server: " .. label)
            return false
        end
    end
    if (not isAdminHop) and (not isManualHop) and State.isDeltaKeyLocked() then
        local nowKl = os.clock()
        if (nowKl - (tsState.lastKeyLockLogAt or 0)) >= 30.0 then
            tsState.lastKeyLockLogAt = nowKl
            local dk = State.getDeltaKeyStatus(false)
            Watcher.recordAction("KEYLOCK", "Blocked hop (" .. label .. ") - Delta Key-Lock active (" .. tostring(dk.shortText) .. ")")
        end
        return false
    end
    local now = os.clock()
    if isHopping or (tsState.lastHopAt > 0 and (now - tsState.lastHopAt) < 15) then
        return false
    end
    local isUnknownUiHop = string.find(lowerLabel, "ui dodge hop (unknown)", 1, true) ~= nil
    if isUnknownUiHop then
        if now < (tsState.unknownHopCircuitUntil or 0) then
            if not State.isDead and not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            ctx.survival.setProxDodgeHold(10.0, "HOP_CIRCUIT_BREAKER: Sky Perch hold")
            return false
        end
        tsState.unknownHopTimestamps = tsState.unknownHopTimestamps or {}
        local pruned = {}
        for _, ts in ipairs(tsState.unknownHopTimestamps) do
            if (now - ts) <= 300 then
                table.insert(pruned, ts)
            end
        end
        table.insert(pruned, now)
        tsState.unknownHopTimestamps = pruned
        if #pruned >= 5 then
            tsState.unknownHopCircuitUntil = now + 180.0
            tsState.unknownHopTimestamps = {}
            Watcher.recordAction("HOP_CIRCUIT_BREAKER", "Blocked UI Dodge (Unknown) hop loop (>=5 in 5m); holding Sky Perch 180s")
            if not State.isDead and not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            ctx.survival.setProxDodgeHold(10.0)
            return false
        end
    end
    if opts.isCrowdHop and now < tsState.hopScanCooldownUntil then
        return false
    end
    if isBadServerReason(label) then
        recordBadServer(game.JobId, label)
    end
    tsState.activeHopIsCrowd = opts.isCrowdHop == true
    if opts.isCrowdHop == true then
        tsState.lastCrowdScanAt = now
    end
    isHopping = true
    Watcher.recordAction("HOP", label .. " triggered")
    ctx.notify("Server Hop", label .. ": scanning servers...", 4, "shield-alert")
    local useSafeZoneStage = (opts.safeZoneStage ~= false) and ((opts.safeZoneStage == true) or (opts.preferHighPop == true) or (opts.emergency == true))
    tsState.activeHopSafeZoneStage = useSafeZoneStage
    if useSafeZoneStage and not State.isDead then
        if not Movement.isInSafeZone() then
            Movement.tpToSafeZone({ emergency = true })
        end
    elseif opts.isCrowdHop ~= true and not State.isDead and not Movement.isAtSkyPerch(80) then
        Movement.tpToSkyPerch({ emergency = true })
    end

    task.spawn(function()
        local initiatedTeleport = false
        pcall(function()
            local preferHighPop = (opts.preferHighPop == true) or (Config.get("rep_enabled") == true and opts.preferHighPop ~= false)
            local preferLowPop = (not preferHighPop) and (Config.get("surv_low_pop_hop") == true)
            local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
            local fallbackMode = preferHighPop and "High-Pop" or (opts.fallbackMode or Config.get("surv_crowd_hop_fallback") or "Smart (Lower Only)")
            local currentPlayerCount = #Players:GetPlayers()
            local visitedTtl = preferHighPop and 900 or nil
            local maxScanPages = preferHighPop and 6 or 4

            local badMap = getBadServerExpiryMap()
            local excludedBad = {}
            local candidates = {}
            local selectedList = {}
            local usedPoolCache = false
            local usedExcludedBadFallback = false
            local cachedPoolExpiresAt = 0
            local savedNextCursor = nil

            if preferHighPop then
                local cachedList, cExp, cCur = highPopPoolState.loadFiltered(visitedTtl, badMap)
                savedNextCursor = cCur
                if opts.forceRefreshPool ~= true and #cachedList >= 1 then
                    table.sort(cachedList, function(a, b)
                        local sa = ServerHopService.computeHighPopServerScore(a)
                        local sb = ServerHopService.computeHighPopServerScore(b)
                        if sa ~= sb then
                            return sa > sb
                        end
                        return (tonumber(a.ping) or 9999) < (tonumber(b.ping) or 9999)
                    end)
                    selectedList = cachedList
                    candidates = cachedList
                    usedPoolCache = true
                    cachedPoolExpiresAt = cExp
                end
            end

            if not usedPoolCache then
                local highPopStrongCount = 0
                local cursor = (preferHighPop and opts.forceRefreshPool ~= true) and savedNextCursor or nil
                local startedWithSavedCursor = (cursor ~= nil)
                local wrappedCursor = false
                for _ = 1, maxScanPages do
                    local decoded = fetchPublicServersPage(cursor, preferHighPop and "Desc" or "Asc")
                    if not decoded or type(decoded.data) ~= "table" then
                        if startedWithSavedCursor and not wrappedCursor then
                            cursor = nil
                            wrappedCursor = true
                        else
                            break
                        end
                    else
                        local foundUnderCap = false
                        for _, srv in ipairs(decoded.data) do
                            local sid = srv.id
                            local playing = tonumber(srv.playing) or 0
                            local maxP = tonumber(srv.maxPlayers) or 20
                            if type(sid) == "string"
                                and #sid > 0
                                and sid ~= game.JobId
                                and not State.isServerVisited(sid, visitedTtl)
                                and not highPopPoolState.isDryServer(sid)
                                and playing > 0
                                and playing < maxP
                                and ((not preferHighPop) or playing >= 6)
                            then
                                local item = {
                                    id = sid,
                                    playing = playing,
                                    maxPlayers = maxP,
                                    ping = tonumber(srv.ping) or 9999,
                                    badExpiresAt = badMap[sid] or 0,
                                }
                                if item.badExpiresAt > 0 then
                                    table.insert(excludedBad, item)
                                else
                                    table.insert(candidates, item)
                                    if playing >= 12 then
                                        highPopStrongCount = highPopStrongCount + 1
                                    end
                                    if playing <= maxPlayersCap then
                                        foundUnderCap = true
                                    end
                                end
                            end
                        end
                        cursor = decoded.nextPageCursor
                        if (not cursor or #tostring(cursor) == 0) and startedWithSavedCursor and not wrappedCursor and #candidates == 0 then
                            cursor = nil
                            wrappedCursor = true
                        elseif not cursor or #tostring(cursor) == 0 or (preferLowPop and foundUnderCap) or (preferHighPop and highPopStrongCount >= 24) then
                            break
                        end
                    end
                end
                savedNextCursor = (type(cursor) == "string" and #cursor > 0) and cursor or nil

                if #candidates == 0 and #excludedBad > 0 then
                    table.sort(excludedBad, function(a, b)
                        return a.badExpiresAt < b.badExpiresAt
                    end)
                    candidates = excludedBad
                    usedExcludedBadFallback = true
                end

                if preferHighPop then
                    table.sort(candidates, function(a, b)
                        local sa = ServerHopService.computeHighPopServerScore(a)
                        local sb = ServerHopService.computeHighPopServerScore(b)
                        if sa ~= sb then
                            return sa > sb
                        end
                        return (tonumber(a.ping) or 9999) < (tonumber(b.ping) or 9999)
                    end)
                else
                    local yieldMemMap = badServerState.ensureYieldMemLoaded()
                    local nowHopSec = os.time()
                    table.sort(candidates, function(a, b)
                        local sa = ServerHopService.computeServerCandidateScore(a, yieldMemMap, nowHopSec)
                        local sb = ServerHopService.computeServerCandidateScore(b, yieldMemMap, nowHopSec)
                        if sa ~= sb then
                            return sa < sb
                        end
                        return a.playing < b.playing
                    end)
                end

                if preferHighPop then
                    for _, minPlrs in ipairs({ 12, 8, 6 }) do
                        for _, srv in ipairs(candidates) do
                            if srv.playing >= minPlrs then
                                table.insert(selectedList, srv)
                            end
                        end
                        if #selectedList > 0 then
                            break
                        end
                    end
                    if #selectedList == 0 then
                        tsState.hopScanCooldownUntil = os.clock() + 30
                        Watcher.recordAction("HOP", "Stay: no high-pop server (>=6 plrs) available")
                        ctx.notify("Server Hop", "No high-pop server (>=6 plrs); staying (30s retry)", 3, "shield")
                        return
                    end
                elseif preferLowPop then
                    for _, srv in ipairs(candidates) do
                        if srv.playing <= maxPlayersCap then
                            table.insert(selectedList, srv)
                        end
                    end
                    if #selectedList == 0 then
                        if fallbackMode == "Strict (<= Cap Only)" then
                            tsState.hopScanCooldownUntil = os.clock() + 60
                            Watcher.recordAction("HOP", "Stay: no server <= " .. maxPlayersCap .. " plrs (Strict)")
                            ctx.notify("Server Hop", "No server <= " .. maxPlayersCap .. " plrs; staying (60s cooldown)", 3, "shield")
                            return
                        elseif fallbackMode == "Smart (Lower Only)" then
                            for _, srv in ipairs(candidates) do
                                if srv.playing < currentPlayerCount then
                                    table.insert(selectedList, srv)
                                end
                            end
                            if #selectedList == 0 then
                                tsState.hopScanCooldownUntil = os.clock() + 60
                                Watcher.recordAction("HOP", "Stay: server (" .. currentPlayerCount .. " plrs) already lowest")
                                ctx.notify("Server Hop", "Current server (" .. currentPlayerCount .. " plrs) is already lowest", 3, "shield")
                                return
                            end
                        else
                            selectedList = candidates
                        end
                    end
                else
                    selectedList = candidates
                end
            end

            if #selectedList > 0 then
                local best = selectedList[1]
                if preferHighPop and not usedExcludedBadFallback then
                    local remaining = {}
                    local sourceList = usedPoolCache and selectedList or candidates
                    for _, srv in ipairs(sourceList) do
                        if srv.id ~= best.id and (tonumber(srv.playing) or 0) >= 6 and (tonumber(srv.badExpiresAt) or 0) <= 0 then
                            table.insert(remaining, srv)
                            if #remaining >= highPopPoolState.maxSave then
                                break
                            end
                        end
                    end
                    highPopPoolState.save(remaining, usedPoolCache and cachedPoolExpiresAt or nil, savedNextCursor)
                end
                State.markServerVisited(best.id)
                tsState.activeHopCandidates = selectedList
                tsState.activeHopIndex = 1
                tsState.activeHopCreatedAt = os.clock()
                tsState.activeHopIsCrowd = opts.isCrowdHop == true
                tsState.activeHopPreferHighPop = preferHighPop
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackJobId = ""
                tsState.activeHopFallbackUntil = 0
                ensureHopInitFailedListener()
                initiatedTeleport = true
                tsState.lastHopAt = os.clock()
                hopShieldUntil = os.clock() + 6.0
                State.isHopShieldActive = true
                _G.GenesisIntentionalTeleportAt = os.clock()
                badServerState.flushCurrentServerYield({ isHopDeparture = true })
                local okTp = pcall(function()
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, best.id, LocalPlayer)
                end)
                if okTp then
                    State.recordHop()
                    appendHopHistory({
                        source = "SPTS_HOP",
                        reason = label,
                        targetJobId = best.id,
                        targetPlaying = best.playing,
                        currentPlaying = currentPlayerCount,
                    })
                else
                    highPopPoolState.popServer(best.id)
                    initiatedTeleport = false
                    hopShieldUntil = 0
                    State.isHopShieldActive = false
                    tsState.activeHopSafeZoneStage = false
                end
                return
            end

            if (not opts.isCrowdHop) and (not preferHighPop) then
                _G.GenesisIntentionalTeleportAt = os.clock()
                initiatedTeleport = true
                tsState.lastHopAt = os.clock()
                tsState.activeHopIsCrowd = false
                tsState.activeHopFallbackAttempted = true
                tsState.activeHopFallbackJobId = tostring(game.JobId or "")
                tsState.activeHopFallbackUntil = os.clock() + 6.0
                ensureHopInitFailedListener()
                hopShieldUntil = os.clock() + 6.0
                tsState.activeHopCreatedAt = os.clock()
                State.isHopShieldActive = true
                local okTp = pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                if okTp then
                    State.recordHop()
                    appendHopHistory({
                        source = "SPTS_HOP",
                        reason = label .. " (Empty API Fallback)",
                        targetJobId = "random",
                        targetPlaying = 0,
                        currentPlaying = currentPlayerCount,
                    })
                else
                    initiatedTeleport = false
                    hopShieldUntil = 0
                    State.isHopShieldActive = false
                    tsState.activeHopSafeZoneStage = false
                end
                return
            end

            tsState.hopScanCooldownUntil = os.clock() + 60
            Watcher.recordAction("HOP", "Stay: no valid servers from API")
        end)
        isHopping = false
        if not initiatedTeleport then
            hopShieldUntil = 0
            State.isHopShieldActive = false
            tsState.activeHopSafeZoneStage = false
        end
    end)
    return true
end


function ServerHopService.destroy()
    if tsState and tsState.hopInitFailedConn then
        pcall(function()
            tsState.hopInitFailedConn:Disconnect()
        end)
        tsState.hopInitFailedConn = nil
    end
    if tsState then
        tsState.activeHopCandidates = nil
        tsState.activeHopIndex = 0
        tsState.activeHopCreatedAt = 0
        tsState.activeHopIsCrowd = false
        tsState.activeHopSafeZoneStage = false
        tsState.activeHopFallbackAttempted = false
        tsState.activeHopFallbackJobId = ""
        tsState.activeHopFallbackUntil = 0
        tsState.crowdOverSince = 0
        tsState.unknownHopTimestamps = {}
        tsState.unknownHopCircuitUntil = 0
    end
    isHopping = false
    hopShieldUntil = 0
    State.isHopShieldActive = false
    privateServerState.pvpOffFired = false
    highPopPoolState.cachedPoolSizeAt = 0
    badServerState.yieldMem.sessionStartAt = 0
    badServerState.yieldMem.sessionStartShards = 0
    badServerState.yieldMem.sessionStartKills = 0
    badServerState.yieldMem.sessionStartGrief = 0
    badServerState.yieldMem.sessionStartDodges = 0
    badServerState.yieldMem.combatActiveSec = 0
    badServerState.yieldMem.trainActiveSec = 0
    badServerState.yieldMem.lastModeTickAt = 0
    badServerState.yieldMem.lastFlushAt = 0
    badServerState.yieldMem.saveInFlight = false
end

return ServerHopService
