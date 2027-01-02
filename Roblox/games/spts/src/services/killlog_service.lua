-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- --- Dependencies ---
local Config = require("config")
local State = require("state")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local ACTION_COOLDOWN_SEC = 1.0
local AUTO_REFRESH_SEC = 30.0
local REL_CHECK_COOLDOWN_SEC = 60.0

local NON_PLAYER_CAUSE_LABELS = {
    PPArea = "PP Area",
    BTArea = "BT Area",
    PPTool = "PP Tool",
    FSTarget = "FS Target",
    BTChain = "Body Chain",
    Weight = "Leg Weight",
    Monster = "Monster",
    Reflect = "Reflect",
    Reset = "Reset",
    Fell = "Fell",
    Unknown = "Unknown",
}

-- --- Module ---
local KillLogService = {}

local remoteConn = nil
local squadRemoteConn = nil
local boundSquadRemote = nil
local appliedAllyFriendlyFire = false
local appliedSquadPrivacy = {
    HideSquadOnline = false,
    HideSquadPower = false,
}
local squadOnlineState = {
    onlineCount = 0,
    hereCount = 0,
    warpableCount = 0,
    updatedAt = 0,
    gangId = 0,
}
local boundRemote = nil
local marksByUid = {}
local squadCountsById = {}
local defeatLogData = {}
local blackListData = {}
local blackListByUid = {}
local dataStatusText = ""
local relStatusText = ""
local actionCooldowns = {}
local lastAutoRefreshAt = 0
local lastRelCheckAt = 0
local pollState = {
    uiActive = false,
    initialLoadedRefreshed = false,
    lastKnownDeaths = 0,
    lastKnownKills = 0,
    deathRetryAt = 0,
    nemesisByUid = {},
    nemesisByName = {},
}

-- --- Helpers ---
local function formatDefeatCause(row)
    local cause = tostring(row.X or "Unknown")
    local label = NON_PLAYER_CAUSE_LABELS[cause] or cause
    local detail = row.XD
    if detail == nil or tostring(detail) == "" then
        return label
    end
    if cause == "Monster" or cause == "Reflect" then
        return label .. ": " .. tostring(detail)
    end
    local num = tonumber(detail)
    if num then
        return label .. " (" .. State.formatNumber(num) .. ")"
    end
    return label .. ": " .. tostring(detail)
end
local function getKillLogRemote()
    local rem = ReplicatedStorage:FindFirstChild("KillLogRemote")
    if rem and rem:IsA("RemoteEvent") then
        return rem
    end
    return nil
end

local function getPlayerUid(plr)
    if typeof(plr) == "Instance" and plr:IsA("Player") then
        return plr.UserId
    end
    local num = tonumber(plr)
    return num
end

local function lookupByUid(tbl, uid)
    if type(tbl) ~= "table" or not uid then
        return nil
    end
    return tbl[uid] or tbl[tostring(uid)]
end

local function rebuildBlackListIndex()
    blackListByUid = {}
    if type(blackListData) == "table" then
        for k, v in pairs(blackListData) do
            if type(v) == "table" then
                local uid = tonumber(v.UserId or v.UID or v.Id or k)
                if uid then
                    blackListByUid[uid] = true
                end
            elseif v == true then
                local uid = tonumber(k)
                if uid then
                    blackListByUid[uid] = true
                end
            elseif tonumber(v) then
                blackListByUid[tonumber(v)] = true
            end
        end
    end
    if type(pollState.rebuildNemesisIndex) == "function" then
        pollState.rebuildNemesisIndex()
    end
end

pollState.rebuildNemesisIndex = function()
    pollState.nemesisByUid = {}
    pollState.nemesisByName = {}
    if type(defeatLogData) ~= "table" then
        return
    end
    local iter = (#defeatLogData > 0) and ipairs or pairs
    for _, row in iter(defeatLogData) do
        if type(row) == "table" then
            local isEnv = (type(row.X) == "string" and #row.X > 0)
            if not isEnv then
                local count = tonumber(row.K) or 0
                local aliveLostMin = tonumber(row.AT) or 0
                local isAfk = (row.TR == true)
                if count >= 1 then
                    local uid = tonumber(row.UserId or row.UID or row.Id or row.U)
                    local rawName = tostring(row.N or row.Name or row.PlayerName or row.Killer or "")
                    local entry = {
                        name = rawName,
                        userId = uid,
                        count = count,
                        aliveLostMin = aliveLostMin,
                        isAfk = isAfk,
                    }
                    if uid and uid > 0 then
                        local prev = pollState.nemesisByUid[uid]
                        if (not prev) or aliveLostMin > prev.aliveLostMin or (aliveLostMin == prev.aliveLostMin and count > prev.count) then
                            pollState.nemesisByUid[uid] = entry
                        end
                    end
                    if #rawName > 0 then
                        local key = string.lower(rawName)
                        local prev = pollState.nemesisByName[key]
                        if (not prev) or aliveLostMin > prev.aliveLostMin or (aliveLostMin == prev.aliveLostMin and count > prev.count) then
                            pollState.nemesisByName[key] = entry
                        end
                    end
                end
            end
        end
    end
end

local function fireKillLogAction(actionName, uidArg)
    local remote = getKillLogRemote()
    if not remote then
        return false, "KillLogRemote not found"
    end
    local key = tostring(actionName)
    local now = os.clock()
    if (now - (actionCooldowns[key] or 0)) < ACTION_COOLDOWN_SEC then
        return false, "throttled"
    end
    actionCooldowns[key] = now
    local ok, err = pcall(function()
        remote:FireServer(actionName, uidArg)
    end)
    if ok then
        State.remoteCount = State.remoteCount + 1
    end
    return ok, err
end

local function bindRemoteEvents()
    local remote = getKillLogRemote()
    if not remote then
        return false
    end
    if boundRemote == remote and remoteConn then
        return true
    end
    if remoteConn then
        pcall(function()
            remoteConn:Disconnect()
        end)
        remoteConn = nil
    end
    boundRemote = remote
    local ok, conn = pcall(function()
        return remote.OnClientEvent:Connect(function(kind, arg1, arg2)
            if kind == "Marks" then
                marksByUid = type(arg1) == "table" and arg1 or {}
                squadCountsById = type(arg2) == "table" and arg2 or {}
            elseif kind == "Data" then
                if type(arg1) == "table" then
                    if type(arg1.Rows) == "table" then
                        defeatLogData = arg1.Rows
                        blackListData = {}
                        for _, row in ipairs(arg1.Rows) do
                            if type(row) == "table" and row.B == true then
                                table.insert(blackListData, row)
                            end
                        end
                    else
                        defeatLogData = arg1.DefeatLog or arg1.KillLog or arg1.Log or arg1.Logs or arg1
                        blackListData = arg1.BlackList or arg1.Blacklist or {}
                    end
                else
                    defeatLogData = {}
                    blackListData = {}
                end
                dataStatusText = type(arg2) == "table" and tostring(arg2.Text or "") or (type(arg2) == "string" and arg2 or "")
                rebuildBlackListIndex()
            elseif kind == "Rel" then
                relStatusText = type(arg1) == "table" and tostring(arg1.Text or "") or tostring(arg1 or "")
            end
        end)
    end)
    if ok and conn then
        remoteConn = conn
        return true
    end
    return false
end

local function syncAllyFriendlyFire()
    if not State.isSaveLoaded() then
        return
    end
    if Config.get("squad_prevent_ally_dmg") ~= true then
        appliedAllyFriendlyFire = false
        return
    end
    local data = State.getClientData()
    local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if settings and settings.AllyFriendlyFire == true then
        appliedAllyFriendlyFire = true
        return
    end
    if settings and settings.AllyFriendlyFire == false then
        appliedAllyFriendlyFire = false
    end
    if appliedAllyFriendlyFire then
        return
    end
    if State.fireRemoteThrottled("setting_ally_friendly_fire", 3.0, { "Setting", "AllyFriendlyFire", true }) then
        appliedAllyFriendlyFire = true
    end
end

local function getCurrentSquadId()
    local data = State.getClientData()
    if type(data) == "table" and type(data.Gang) == "table" then
        return tonumber(data.Gang.Id) or 0
    end
    return 0
end

local function resetSquadOnlineState(gangId)
    squadOnlineState = {
        onlineCount = 0,
        hereCount = 0,
        warpableCount = 0,
        updatedAt = 0,
        gangId = gangId or 0,
    }
end

local function ensureSquadOnlineFresh()
    local gangId = getCurrentSquadId()
    if gangId <= 0 or (squadOnlineState.gangId ~= 0 and squadOnlineState.gangId ~= gangId) then
        resetSquadOnlineState(0)
    end
end

local function onSquadMembersEvent(...)
    local first = select(1, ...)
    if first ~= "SquadMembers" and (type(first) ~= "table" or first[1] ~= "SquadMembers") then
        return
    end
    local args = type(first) == "table" and first or { ... }
    if args[1] ~= "SquadMembers" then
        return
    end
    local gangId = getCurrentSquadId()
    if gangId <= 0 then
        resetSquadOnlineState(0)
        return
    end
    local payload = args[2]
    if type(payload) ~= "table" or type(payload.On) ~= "table" then
        return
    end
    local sqInfo = State.getSquadPointsInfo()
    local hereCount = sqInfo.inSquad and 1 or 0
    local warpableCount = 0
    local selfUid = LocalPlayer and LocalPlayer.UserId or nil
    for k, status in pairs(payload.On) do
        local uid = tonumber(k)
        local st = tonumber(status)
        if uid and not (selfUid and uid == selfUid) then
            if st == 3 then
                hereCount = hereCount + 1
            elseif st == 1 or st == 2 then
                warpableCount = warpableCount + 1
            end
        end
    end
    squadOnlineState = {
        onlineCount = hereCount + warpableCount,
        hereCount = hereCount,
        warpableCount = warpableCount,
        updatedAt = os.clock(),
        gangId = gangId,
    }
end

local function bindSquadRemoteEvents()
    local remote = State.getRemote()
    if not remote or not remote:IsA("RemoteEvent") then
        return false
    end
    if boundSquadRemote == remote and squadRemoteConn then
        return true
    end
    if squadRemoteConn then
        pcall(function()
            squadRemoteConn:Disconnect()
        end)
        squadRemoteConn = nil
    end
    boundSquadRemote = remote
    local ok, conn = pcall(function()
        return remote.OnClientEvent:Connect(onSquadMembersEvent)
    end)
    if ok and conn then
        squadRemoteConn = conn
        return true
    end
    return false
end

local function syncSquadPrivacySetting(cfgKey, settingKey)
    if not State.isSaveLoaded() then
        return
    end
    if Config.get(cfgKey) ~= true then
        appliedSquadPrivacy[settingKey] = false
        return
    end
    local data = State.getClientData()
    local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if settings and settings[settingKey] == true then
        appliedSquadPrivacy[settingKey] = true
        return
    end
    if settings and settings[settingKey] == false then
        appliedSquadPrivacy[settingKey] = false
    end
    if appliedSquadPrivacy[settingKey] then
        return
    end
    if State.fireRemoteThrottled("setting_" .. settingKey, 3.0, { "Setting", settingKey, true }) then
        appliedSquadPrivacy[settingKey] = true
    end
end

local function syncSquadPrivacy()
    syncSquadPrivacySetting("squad_hide_online", "HideSquadOnline")
    syncSquadPrivacySetting("squad_hide_power", "HideSquadPower")
end

-- --- Public Actions ---
function KillLogService.isAvailable()
    return getKillLogRemote() ~= nil
end

function KillLogService.refresh()
    bindRemoteEvents()
    return fireKillLogAction("Get", nil)
end

function KillLogService.checkRelations()
    local remote = getKillLogRemote()
    if not remote then
        return false, "KillLogRemote not found"
    end
    local now = os.clock()
    if (now - lastRelCheckAt) < REL_CHECK_COOLDOWN_SEC then
        return false, "throttled"
    end
    lastRelCheckAt = now
    local ok, err = pcall(function()
        remote:FireServer("RelCheck")
    end)
    if ok then
        State.remoteCount = State.remoteCount + 1
    end
    return ok, err
end

function KillLogService.saveToBlackList(uid)
    local numUid = tonumber(uid)
    if not numUid then
        return false, "invalid uid"
    end
    return fireKillLogAction("Save", numUid)
end

function KillLogService.removeFromBlackList(uid)
    local numUid = tonumber(uid)
    if not numUid then
        return false, "invalid uid"
    end
    return fireKillLogAction("Remove", numUid)
end

function KillLogService.setUiActive(flag)
    pollState.uiActive = flag == true
end

function KillLogService.warpToRevenge(uid)
    local numUid = tonumber(uid)
    if not numUid then
        return false, "invalid uid"
    end
    local ok, err = fireKillLogAction("Warp", numUid)
    if ok then
        _G.GenesisIntentionalTeleportAt = os.clock()
    end
    return ok, err
end

function KillLogService.toggleTag(uid)
    local numUid = tonumber(uid)
    if not numUid then
        return false, "invalid uid"
    end
    return fireKillLogAction("Tag", numUid)
end

function KillLogService.setSquadPrivacy(settingKey, enabled)
    if settingKey ~= "HideSquadOnline" and settingKey ~= "HideSquadPower" then
        return false, "invalid setting key"
    end
    local val = enabled == true
    local ok, err = State.fireRemoteThrottled("setting_" .. settingKey, 1.0, { "Setting", settingKey, val })
    if ok then
        appliedSquadPrivacy[settingKey] = val
    end
    return ok, err
end

function KillLogService.warpToSquadMember(uid)
    local numUid = tonumber(uid)
    if not numUid then
        return false, "invalid uid"
    end
    local ok, err = State.fireRemoteThrottled("squad_warp", 5.0, { "SquadWarpRequest", tostring(numUid) })
    if ok then
        _G.GenesisIntentionalTeleportAt = os.clock()
    end
    return ok, err
end

-- --- Queries ---
function KillLogService.getMarkForPlayer(plr)
    local uid = getPlayerUid(plr)
    if not uid then
        return nil
    end
    local mark = lookupByUid(marksByUid, uid)
    if type(mark) == "string" and #mark > 0 then
        return mark
    end
    return nil
end

function KillLogService.isRevengeTarget(plr)
    local mark = KillLogService.getMarkForPlayer(plr)
    if not mark then
        return false
    end
    if mark == "S" or string.sub(mark, 1, 1) == "R" then
        return true
    end
    return string.find(string.lower(mark), "revenge", 1, true) ~= nil
end

function KillLogService.isBlackListed(plr)
    local uid = getPlayerUid(plr)
    if not uid then
        return false
    end
    if blackListByUid[uid] == true then
        return true
    end
    local mark = KillLogService.getMarkForPlayer(plr)
    if mark == "B" then
        return true
    end
    if mark and string.find(string.lower(mark), "blacklist", 1, true) ~= nil then
        return true
    end
    return false
end

function KillLogService.isSameSquadMember(plr)
    local uid = getPlayerUid(plr)
    if not uid then
        return false
    end
    local data = State.getClientData()
    if type(data) == "table"
        and type(data.Gang) == "table"
        and (tonumber(data.Gang.Id) or 0) > 0
        and type(data.Gang.Info) == "table"
        and type(data.Gang.Info.Members) == "table"
    then
        local members = data.Gang.Info.Members
        if members[uid] ~= nil or members[tostring(uid)] ~= nil then
            return true
        end
        local plrName = (typeof(plr) == "Instance" and plr:IsA("Player")) and plr.Name or nil
        if plrName then
            for _, entry in pairs(members) do
                if type(entry) == "table" and entry[1] == plrName then
                    return true
                end
            end
        end
    end
    return false
end

function KillLogService.isAllySquadMember(plr)
    if KillLogService.isSameSquadMember(plr) then
        return true
    end
    local uid = getPlayerUid(plr)
    if not uid then
        return false
    end
    local mark = KillLogService.getMarkForPlayer(plr)
    if mark == "A" then
        return true
    end
    if mark and string.find(string.lower(mark), "ally", 1, true) ~= nil then
        return true
    end
    return false
end

function KillLogService.isEnemySquadMember(plr)
    local uid = getPlayerUid(plr)
    if not uid then
        return false
    end
    local mark = KillLogService.getMarkForPlayer(plr)
    if mark == "E" then
        return true
    end
    if mark and string.find(string.lower(mark), "enemy", 1, true) ~= nil then
        return true
    end
    return false
end

function KillLogService.hasNearbyThreatPlayer(centerPos, radius, opts)
    if typeof(centerPos) ~= "Vector3" then
        return false, nil
    end
    local r = tonumber(radius) or 160
    local allowFriends = type(opts) ~= "table" or opts.allowFriends ~= false
    local allowSquad = type(opts) ~= "table" or opts.allowSquad ~= false
    local localFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local rawPP = tonumber(State.getStat("PP")) or 0
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local nearestPlr = nil
    local bestDist = r
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character then
            local skipFriend = allowFriends and State.isFriendCached(plr, false)
            local skipSquad = allowSquad and KillLogService.isAllySquadMember(plr)
            if not skipFriend and not skipSquad then
                local pChar = plr.Character
                local pHum = pChar:FindFirstChildOfClass("Humanoid")
                local pHrp = pChar:FindFirstChild("HumanoidRootPart")
                local inSafe = pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil
                if pHum and pHum.Health > 0 and not inSafe and pHrp then
                    local maxHp = State.getPlayerRealMaxHp(pHum)
                    local invisAttr = plr:GetAttribute("SPTS_Invisible")
                    local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
                    local enemyCanMeltUs = (enemyInvisPP ~= nil and rawPP > 0 and enemyInvisPP >= (rawPP * 10))
                    local isNemesis = select(1, KillLogService.isNemesis(plr)) == true
                    local rep = tonumber(State.getPlayerReputation(plr)) or 0
                    local intel = State.getPlayerPowerIntel(plr)
                    local isGlassCannon = type(intel) == "table" and intel.isGlassCannon == true
                    local intelPowerRatio = type(intel) == "table" and tonumber(intel.powerRatio) or nil
                    local intelObservedDmg = type(intel) == "table" and tonumber(intel.observedDmg) or 0
                    local intelTop100 = type(intel) == "table" and intel.lbPlace ~= nil and intel.lbPlace <= 100 and intel.isPowerBoard ~= false
                    local isHostileMark = KillLogService.isBlackListed(plr)
                        or KillLogService.isEnemySquadMember(plr)
                        or KillLogService.isRevengeTarget(plr)
                    local isHarmless = (maxHp > 0
                        and localFS >= (maxHp * 10)
                        and (not enemyCanMeltUs)
                        and (not isNemesis)
                        and (rep >= 0)
                        and (not isGlassCannon)
                        and (intelPowerRatio == nil or intelPowerRatio < 0.6)
                        and (intelObservedDmg <= 0)
                        and (not intelTop100)
                        and (not isHostileMark)
                        and (myMaxHp <= 0 or maxHp < (myMaxHp * 0.50)))
                    if not isHarmless then
                        local d = (pHrp.Position - centerPos).Magnitude
                        if d <= bestDist then
                            bestDist = d
                            nearestPlr = plr
                        end
                    end
                end
            end
        end
    end
    return nearestPlr ~= nil, nearestPlr
end

function KillLogService.getDefeatLogEntries()
    local out = {}
    if type(defeatLogData) ~= "table" then
        return out
    end
    for k, v in pairs(defeatLogData) do
        if type(v) == "table" and (v.UserId or v.UID or v.Name or v.PlayerName or v.Killer) then
            table.insert(out, v)
        elseif type(k) == "number" and type(v) == "table" then
            table.insert(out, v)
        end
    end
    return out
end

function KillLogService.getRecentDefeats(limit)
    local maxRows = math.max(1, tonumber(limit) or 5)
    local rows = {}
    if type(defeatLogData) == "table" then
        local idx = 0
        local iter = (#defeatLogData > 0) and ipairs or pairs
        for _, row in iter(defeatLogData) do
            if type(row) == "table" and (tonumber(row.K) or 0) > 0 then
                idx = idx + 1
                local isEnv = type(row.X) == "string" and #row.X > 0
                local cause = isEnv and formatDefeatCause(row) or "Player"
                local name = isEnv and cause or tostring(row.N or row.Name or row.PlayerName or row.Killer or "Unknown")
                table.insert(rows, {
                    name = name,
                    count = tonumber(row.K) or 0,
                    cause = cause,
                    time = tonumber(row.T) or 0,
                    aliveLostMin = tonumber(row.AT) or 0,
                    isAfk = row.TR == true,
                    _idx = idx,
                })
            end
        end
    end
    table.sort(rows, function(a, b)
        local tA = a.time or 0
        local tB = b.time or 0
        if tA ~= tB then
            return tA > tB
        end
        local atA = a.aliveLostMin or 0
        local atB = b.aliveLostMin or 0
        if atA ~= atB then
            return atA > atB
        end
        local cA = a.count or 0
        local cB = b.count or 0
        if cA ~= cB then
            return cA > cB
        end
        return (a._idx or 0) < (b._idx or 0)
    end)
    local outCount = math.min(#rows, maxRows)
    local trimmed = {}
    for i = 1, outCount do
        local r = rows[i]
        trimmed[i] = {
            name = r.name,
            count = r.count,
            cause = r.cause,
            time = r.time,
            aliveLostMin = r.aliveLostMin,
            isAfk = r.isAfk,
        }
    end
    return trimmed
end

function KillLogService.getBlackListEntries()
    local out = {}
    if type(blackListData) ~= "table" then
        return out
    end
    for k, v in pairs(blackListData) do
        if type(v) == "table" then
            table.insert(out, v)
        elseif v == true or tonumber(v) then
            table.insert(out, { UserId = tonumber(v) or tonumber(k) })
        end
    end
    return out
end

function KillLogService.getDefeatLogStats()
    local afkDefeatCount = 0
    local highLossCount = 0
    local criticalLossCount = 0
    local playerDefeatCount = 0
    local envDefeatCount = 0
    local maxAliveLostMin = 0
    local worstKillerName = ""
    local worstCause = ""
    if type(defeatLogData) == "table" then
        for _, row in pairs(defeatLogData) do
            if type(row) == "table" then
                if (tonumber(row.K) or 0) > 0 then
                    if type(row.X) == "string" and #row.X > 0 then
                        envDefeatCount = envDefeatCount + 1
                    else
                        playerDefeatCount = playerDefeatCount + 1
                    end
                    local at = tonumber(row.AT) or 0
                    if at >= 1440 then
                        criticalLossCount = criticalLossCount + 1
                    elseif at >= 300 then
                        highLossCount = highLossCount + 1
                    end
                    if row.TR == true then
                        afkDefeatCount = afkDefeatCount + 1
                    end
                    if at > maxAliveLostMin then
                        maxAliveLostMin = at
                        if type(row.X) == "string" and #row.X > 0 then
                            worstKillerName = formatDefeatCause(row)
                        else
                            worstKillerName = tostring(row.N or row.Name or row.PlayerName or row.Killer or "Unknown")
                        end
                        worstCause = worstKillerName
                    end
                end
            end
        end
    end
    return {
        afkDefeatCount = afkDefeatCount,
        highLossCount = highLossCount,
        criticalLossCount = criticalLossCount,
        playerDefeatCount = playerDefeatCount,
        envDefeatCount = envDefeatCount,
        maxAliveLostMin = maxAliveLostMin,
        worstKillerName = worstKillerName,
        worstCause = worstCause,
    }
end

function KillLogService.getSquadOnlineSummary()
    ensureSquadOnlineFresh()
    return {
        onlineCount = squadOnlineState.onlineCount,
        hereCount = squadOnlineState.hereCount,
        warpableCount = squadOnlineState.warpableCount,
        updatedAt = squadOnlineState.updatedAt,
    }
end

function KillLogService.isNemesis(plr)
    if (not plr) or plr == LocalPlayer then
        return false, nil
    end
    if KillLogService.isAllySquadMember(plr) then
        return false, nil
    end
    local uid = getPlayerUid(plr)
    if uid and pollState.nemesisByUid[uid] then
        return true, pollState.nemesisByUid[uid]
    end
    local plrName = nil
    if typeof(plr) == "Instance" and plr:IsA("Player") then
        plrName = plr.Name
    elseif type(plr) == "table" and type(plr.Name) == "string" then
        plrName = plr.Name
    elseif type(plr) == "string" then
        plrName = plr
    end
    if plrName and #plrName > 0 then
        local hit = pollState.nemesisByName[string.lower(plrName)]
        if hit then
            return true, hit
        end
    end
    return false, nil
end

function KillLogService.getOnlineNemeses()
    local out = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer
            and (not State.isFriendCached(plr, false))
            and (not KillLogService.isAllySquadMember(plr))
        then
            local isNem, info = KillLogService.isNemesis(plr)
            if isNem and type(info) == "table" then
                table.insert(out, {
                    player = plr,
                    name = plr.Name,
                    userId = plr.UserId,
                    count = tonumber(info.count) or 0,
                    aliveLostMin = tonumber(info.aliveLostMin) or 0,
                    isAfk = info.isAfk == true,
                })
            end
        end
    end
    table.sort(out, function(a, b)
        if a.aliveLostMin ~= b.aliveLostMin then
            return a.aliveLostMin > b.aliveLostMin
        end
        if a.count ~= b.count then
            return a.count > b.count
        end
        return tostring(a.name) < tostring(b.name)
    end)
    return out
end

function KillLogService.getThreatSummary()
    local revengePlayers = {}
    local blackListPlayers = {}
    local allyPlayers = {}
    local enemyPlayers = {}
    local onlineNemeses = KillLogService.getOnlineNemeses()
    local nemesisPlayers = {}
    for _, row in ipairs(onlineNemeses) do
        table.insert(nemesisPlayers, row.player)
    end

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local isFriend = State.isFriendCached(plr, false)
            local isAlly = KillLogService.isAllySquadMember(plr)
            if KillLogService.isRevengeTarget(plr) and not isFriend and not isAlly then
                table.insert(revengePlayers, plr)
            end
            if KillLogService.isBlackListed(plr) and not isFriend and not KillLogService.isAllySquadMember(plr) then
                table.insert(blackListPlayers, plr)
            end
            if isAlly then
                table.insert(allyPlayers, plr)
            end
            if KillLogService.isEnemySquadMember(plr) and not isFriend and not isAlly then
                table.insert(enemyPlayers, plr)
            end
        end
    end

    return {
        revengeCount = #revengePlayers,
        blackListCount = #blackListPlayers,
        allyCount = #allyPlayers,
        enemyCount = #enemyPlayers,
        nemesisCount = #nemesisPlayers,
        revengePlayers = revengePlayers,
        blackListPlayers = blackListPlayers,
        allyPlayers = allyPlayers,
        enemyPlayers = enemyPlayers,
        nemesisPlayers = nemesisPlayers,
        dataStatus = dataStatusText,
        relStatus = relStatusText,
    }
end

function KillLogService.getSummaryText()
    ensureSquadOnlineFresh()
    if not KillLogService.isAvailable() then
        return "KillLogRemote: Not found"
    end
    local summary = KillLogService.getThreatSummary()
    local logCount = #KillLogService.getDefeatLogEntries()
    local blTotal = #KillLogService.getBlackListEntries()
    local dStats = KillLogService.getDefeatLogStats()
    local lines = {
        string.format(
            "Server Marks: Revenge=%d | BlackList=%d | Ally=%d | Enemy=%d",
            summary.revengeCount,
            summary.blackListCount,
            summary.allyCount,
            summary.enemyCount
        ),
        string.format(
            "Defeat Log: %d (PvP=%d, Env=%d) | Saved BlackList: %d",
            logCount,
            dStats.playerDefeatCount,
            dStats.envDefeatCount,
            blTotal
        ),
    }
    if dStats.maxAliveLostMin > 0 or dStats.afkDefeatCount > 0 then
        local color = "#94A3B8"
        if dStats.maxAliveLostMin >= 1440 then
            color = "#C084FC"
        elseif dStats.maxAliveLostMin >= 300 then
            color = "#FB923C"
        end
        local worstPart = ""
        if dStats.maxAliveLostMin > 0 and #dStats.worstCause > 0 then
            worstPart = " | Worst: " .. State.escapeRichText(dStats.worstCause)
        end
        table.insert(lines, string.format(
            '<font color="%s">Alive Lost Max: %dm | AFK: %d | 5h+: %d | 24h+: %d%s</font>',
            color,
            math.floor(dStats.maxAliveLostMin),
            dStats.afkDefeatCount,
            dStats.highLossCount,
            dStats.criticalLossCount,
            worstPart
        ))
    end
    if squadOnlineState.updatedAt > 0 then
        table.insert(lines, string.format(
            "Squad Online: %d (Here=%d, Warp=%d)",
            squadOnlineState.onlineCount,
            squadOnlineState.hereCount,
            squadOnlineState.warpableCount
        ))
    end
    if #relStatusText > 0 then
        table.insert(lines, "Squad Relation: " .. State.escapeRichText(relStatusText))
    elseif #dataStatusText > 0 then
        table.insert(lines, "Status: " .. State.escapeRichText(dataStatusText))
    end
    return table.concat(lines, "\n")
end

-- --- Lifecycle ---
function KillLogService.init()
    marksByUid = {}
    squadCountsById = {}
    defeatLogData = {}
    blackListData = {}
    blackListByUid = {}
    dataStatusText = ""
    relStatusText = ""
    actionCooldowns = {}
    lastAutoRefreshAt = 0
    lastRelCheckAt = 0
    appliedAllyFriendlyFire = false
    appliedSquadPrivacy = {
        HideSquadOnline = false,
        HideSquadPower = false,
    }
    pollState.uiActive = false
    pollState.initialLoadedRefreshed = false
    pollState.lastKnownDeaths = tonumber(State.deaths) or 0
    pollState.lastKnownKills = (tonumber(State.repKills) or 0) + (tonumber(State.counterKills) or 0)
    pollState.deathRetryAt = 0
    pollState.nemesisByUid = {}
    pollState.nemesisByName = {}
    resetSquadOnlineState(0)
    bindRemoteEvents()
    bindSquadRemoteEvents()
    if State.isSaveLoaded() then
        pollState.initialLoadedRefreshed = true
        lastAutoRefreshAt = os.clock()
        pcall(KillLogService.refresh)
    end
end

function KillLogService.step()
    bindRemoteEvents()
    bindSquadRemoteEvents()
    ensureSquadOnlineFresh()
    syncAllyFriendlyFire()
    syncSquadPrivacy()
    if not State.isSaveLoaded() then
        return
    end
    local now = os.clock()
    local curDeaths = tonumber(State.deaths) or 0
    local curKills = (tonumber(State.repKills) or 0) + (tonumber(State.counterKills) or 0)
    if not pollState.initialLoadedRefreshed then
        pollState.initialLoadedRefreshed = true
        pollState.lastKnownDeaths = curDeaths
        pollState.lastKnownKills = curKills
        lastAutoRefreshAt = now
        KillLogService.refresh()
        return
    end
    if curDeaths ~= pollState.lastKnownDeaths or curKills ~= pollState.lastKnownKills then
        local diedNow = curDeaths > pollState.lastKnownDeaths
        pollState.lastKnownDeaths = curDeaths
        pollState.lastKnownKills = curKills
        if diedNow then
            pollState.deathRetryAt = now + 3.0
        end
        lastAutoRefreshAt = now
        KillLogService.refresh()
        return
    end
    if (pollState.deathRetryAt or 0) > 0 and now >= pollState.deathRetryAt then
        pollState.deathRetryAt = 0
        lastAutoRefreshAt = now
        KillLogService.refresh()
        return
    end
    local shouldPoll = (pollState.uiActive == true) or (Config.get("rep_enabled") == true)
    if shouldPoll and (now - lastAutoRefreshAt) >= AUTO_REFRESH_SEC then
        lastAutoRefreshAt = now
        KillLogService.refresh()
    end
end

function KillLogService.destroy()
    if remoteConn then
        pcall(function()
            remoteConn:Disconnect()
        end)
        remoteConn = nil
    end
    if squadRemoteConn then
        pcall(function()
            squadRemoteConn:Disconnect()
        end)
        squadRemoteConn = nil
    end
    boundRemote = nil
    boundSquadRemote = nil
    marksByUid = {}
    squadCountsById = {}
    defeatLogData = {}
    blackListData = {}
    blackListByUid = {}
    actionCooldowns = {}
    lastRelCheckAt = 0
    appliedAllyFriendlyFire = false
    pollState.uiActive = false
    pollState.initialLoadedRefreshed = false
    pollState.lastKnownDeaths = 0
    pollState.lastKnownKills = 0
    pollState.deathRetryAt = 0
    pollState.nemesisByUid = {}
    pollState.nemesisByName = {}
    appliedSquadPrivacy = {
        HideSquadOnline = false,
        HideSquadPower = false,
    }
    resetSquadOnlineState(0)
end

return KillLogService
