-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer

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
    activeTrainReason = nil,
    longTermTrainStat = nil,
    lastTrainReason = nil,
    lastLongTermTrainStat = nil,
    hopCount = 0,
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
    isKillingIntentActive = false,
    isQuestTalking = false,
    questTalkTarget = nil,
    isRollingPack = false,
    isRepAmbushing = false,
    lastLocalSkillCastAt = 0,
    lastTrainStat = nil,
    lastTrainDualStat = nil,
    lastTrainStatAt = 0,
    uiDodgeHopRequested = false,
    uiDodgeHopReason = nil,
    rejoinHookActive = false,
    isProxDodgeActive = false,
    isHopShieldActive = false,
    uiHopHoldActive = false,
    isUiOpen = false,
    isRepQuestDetour = false,
    isRepSafeZoneStaging = false,
    isBtRetreating = false,
    activeBtStepLabel = "None",
    lastPreWarpAt = 0,
    lastPreWarpFromZone = nil,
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
local initGen = 0
local activeDiedConn = nil
local deathTimestamps = {}
local cachedRemote = nil
local remoteCooldowns = {}
local remoteRateState = {
    windowSec = 1.0,
    maxPerSec = 24,
    maxPriorityPerSec = 36,
    timestamps = {},
    priority = {
        Skill_Invisible = true,
        Skill_Teleport = true,
        BTWeight_Request = true,
        EquipWeight_Request = true,
        ConcealRevealAura = true,
        Respawn = true,
        Skill_SoulAttack_End = true,
        Skill_KillingIntent_End = true,
        Meditation_Request = true,
        FistWeight_Request = true,
        Update_Flying_Status = true,
    },
}
local actionLockState = {
    owner = nil,
    expiresAt = 0,
}
local cachedRankInfo = nil
local lastGuiFallbackAt = 0
local antiBanStats = {
    nativeTpCount = 0,
    flyGlideCount = 0,
    sleighCruiseCount = 0,
    rawCframeCount = 0,
    emergencyCframeCount = 0,
    punchReachBlockedCount = 0,
    maxRawCframeStuds = 0,
    maxEmergencyStuds = 0,
    lastRawCframeAt = 0,
}
local cachedGuiStats = {}
local mirroredData = {}
local mirroredSkins = {}
local VISITED_CACHE_TTL = 1800
local friendCache = {}
local friendPending = {}
local friendRetryAt = {}
local rollingSamples = {}
local lastRollingSampleAt = 0
local ROLLING_WINDOW_SEC = 45
local ROLLING_MIN_SPAN_SEC = 3
local steadyTokenEvents = {}
local lastSteadyTokenVal = nil
local steadyTokenWindowStartAt = 0
local STEADY_TOKEN_WINDOW_SEC = 300
local STEADY_TOKEN_BURST_CAP = 12000
local timeCoinState = {
    coins = 0,
    perCoin = 3600,
    seconds = 0,
    updatedAt = 0,
    loaded = false,
    passes = {},
    rows = {},
    sells = {},
    offers = {},
    lastOfferAt = 0,
}
local function createV138State()
    return {
        rankTokens = {
            rates = {},
            eventMulti = 1,
            repTier = 0,
            repBonusPerTier = 0,
            effectivePerMin = 0,
            loaded = false,
            inRankTokenLookup = false,
        },
        lastResistanceAt = 0,
        lastResistanceEvent = nil,
        resistanceHandler = nil,
        tokenGift = {
            pendingAmount = 0,
            kind = nil,
            breakdown = nil,
            claimed = false,
            lastOfferAt = 0,
            lastClaimedAt = 0,
        },
        guardian = {
            unlocked = false,
            guardingName = nil,
            guardedByName = nil,
            guardedByList = {},
            mission1Pts = 0,
            mission1Goal = 500,
            mission2Min = 0,
            mission2Goal = 300,
            powerSenseUnlocked = false,
            activeLinks = {},
            lastHitAt = 0,
            lastHitPlayer = nil,
            lastShatterAt = 0,
            lastShatterGuardian = nil,
            lastShatterGuarded = nil,
            onShatter = nil,
        },
        powerSense = {
            active = false,
            targets = setmetatable({}, { __mode = "k" }),
        },
    }
end
local v138State = createV138State()
local powerIntelCache = {
    lbMap = {},
    fsMap = {},
    btMap = {},
    ppMap = {},
    deepMaps = { tp = {}, fs = {}, bt = {}, pp = {} },
    boardCounts = { tp = 0, fs = 0, bt = 0, pp = 0 },
    lbRefreshedAt = 0,
    lbCount = 0,
    lbIntervalSec = 45,
    observedOffense = {},
    deepScan = {
        boardIdx = 1,
        page = 2,
        lastReqAt = 0,
        cooldownUntil = 0,
    },
    friendsAsyncLoaded = false,
    rankInfoFailedAt = 0,
}
local DELTA_KEY_STATE_PATH = "GenesisHub/diagnostics/delta_key_state.json"
local DELTA_KEY_DEFAULT_DURATION_SEC = 86400
local deltaKeyState = {
    loaded = false,
    lastReloadAt = 0,
    renewedAt = 0,
    expiresAt = 0,
    durationSec = 86400,
    source = "untracked",
    updatedAt = 0,
}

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

function State.isServerVisited(jobId, ttlOverride)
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
    local age = os.time() - numTs
    if age >= VISITED_CACHE_TTL then
        State.visitedJobIds[jobId] = nil
        return false
    end
    local effectiveTtl = tonumber(ttlOverride) or VISITED_CACHE_TTL
    if age >= effectiveTtl then
        return false
    end
    return true
end

-- --- Number Formatting & Parsing ---
function State.escapeRichText(str)
    local s = tostring(str or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    return s
end

function State.formatNumber(n)
    local num = tonumber(n)
    if not num or num ~= num or num == math.huge or num == -math.huge then
        return "0"
    end
    local absNum = math.abs(num)
    if absNum < 1000 then
        if absNum == math.floor(absNum) then
            return tostring(math.floor(num))
        end
        if math.floor(absNum * 10 + 0.5) < 10000 then
            return string.format("%.1f", num)
        end
    end
    local tier = math.max(1, math.floor(math.log10(math.max(absNum, 1000)) / 3))
    if tier >= #SUFFIXES then
        return string.format("%.2e", num)
    end
    local scaled = num / (10 ^ (tier * 3))
    if math.abs(scaled) >= 100 and math.floor(math.abs(scaled) * 10 + 0.5) >= 10000 then
        tier = tier + 1
        if tier >= #SUFFIXES then
            return string.format("%.2e", num)
        end
        scaled = num / (10 ^ (tier * 3))
    end
    local suf = SUFFIXES[tier + 1] or ""
    if math.abs(scaled) >= 100 then
        return string.format("%.1f%s", scaled, suf)
    end
    return string.format("%.2f%s", scaled, suf)
end

function State.formatPct(pct)
    local p = tonumber(pct) or 0
    if p ~= p or p == math.huge or p == -math.huge then
        p = 0
    end
    p = math.clamp(p, 0, 100)
    if p <= 0 then
        return "0%"
    elseif p >= 100 then
        return "100%"
    elseif p < 0.01 then
        return string.format("%.4f%%", p)
    elseif p < 1 then
        return string.format("%.3f%%", p)
    elseif p < 10 then
        return string.format("%.2f%%", p)
    end
    return string.format("%.1f%%", p)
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
            local lowSuf = string.lower(sufPart)
            local stdPow = SUFFIX_POW[lowSuf]
            local isAllLower = string.match(sufPart, "^[a-z]+$") ~= nil
            local letterActive = isLetterModeActive(opts)
            local pow = nil
            if (not letterActive) or (#sufPart > 1 and stdPow ~= nil) then
                pow = stdPow
            elseif isAllLower then
                pow = decodeLetterPow(sufPart)
            else
                pow = stdPow
            end
            if not pow and isAllLower and (letterActive or (#sufPart > 1 and stdPow == nil)) then
                pow = decodeLetterPow(sufPart)
            end
            if pow then
                return base * (10 ^ pow)
            end
        end
    end
    return 0
end

local function extractTrailingNumberToken(text)
    if type(text) ~= "string" or #text == 0 then
        return nil
    end
    local afterColon = string.match(text, ".*:(.+)$") or text
    local trimmed = string.match(afterColon, "^%s*(.-)%s*$") or ""
    if #trimmed == 0 then
        return nil
    end
    local token = string.match(trimmed, "([^%s]+)$") or trimmed
    token = string.gsub(token, ",", "")
    local sci = string.match(token, "([%+%-]?%d+%.?%d*[eE][%+%-]?%d+)$")
    if sci then
        local num = tonumber(sci)
        if num then
            return num
        end
    end
    local std = string.match(token, "([%+%-]?%d*%.?%d+[A-Za-z]*)$")
    if std and string.match(std, "%d") then
        return State.parseShorthand(std)
    end
    return nil
end

-- --- Player & Character Helpers ---
function State.isPlayerInvisible(plr)
    if typeof(plr) ~= "Instance" or not plr:IsA("Player") then
        return false
    end
    local okAttr, attr = pcall(function()
        return plr:GetAttribute("SPTS_Invisible")
    end)
    if okAttr then
        if (type(attr) == "number" and attr > 0) or attr == true then
            return true
        end
        if attr == 0 or attr == false then
            return false
        end
    end
    local char = plr.Character
    if not char then
        return false
    end
    for _, partName in ipairs({ "UpperTorso", "Torso", "LowerTorso", "LeftUpperArm", "Left Arm" }) do
        local part = char:FindFirstChild(partName)
        if part and part:IsA("BasePart") and part.Transparency >= 0.5 then
            return true
        end
    end
    return false
end

function State.isLocalInvisible()
    return State.isPlayerInvisible(LocalPlayer)
end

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
    if not hum then
        return 100
    end
    local curHpVal = hum:FindFirstChild("HP", true) or hum:FindFirstChild("CurrentHP", true)
    local maxHpVal = hum:FindFirstChild("MaxHP", true)
    if curHpVal and curHpVal:IsA("ValueBase") and maxHpVal and maxHpVal:IsA("ValueBase") then
        local c = tonumber(curHpVal.Value)
        local m = tonumber(maxHpVal.Value)
        if c and m and m > 0 and c == c and m == m then
            local pct = (c / m) * 100
            if pct ~= pct or pct == math.huge or pct == -math.huge then
                return 100
            end
            return math.clamp(pct, 0, 100)
        end
    end
    local h = tonumber(hum.Health)
    local mh = tonumber(hum.MaxHealth)
    if not h or not mh or mh <= 0 or h ~= h or mh ~= mh then
        return 100
    end
    local pct = (h / mh) * 100
    if pct ~= pct or pct == math.huge or pct == -math.huge then
        return 100
    end
    return math.clamp(pct, 0, 100)
end

local STATUS_REP_FALLBACK = {
    innocent = 0,
    protector = 10,
    guardian = 100,
    superhero = 1000,
    hero = 100,
    lawbreaker = -10,
    criminal = -100,
    supervillain = -1000,
    devilish = -5000,
    villain = -100,
}

function State.getPlayerRealMaxHp(plrOrHum)
    if typeof(plrOrHum) ~= "Instance" then
        return 0
    end
    local hum = nil
    if plrOrHum:IsA("Humanoid") then
        hum = plrOrHum
    elseif plrOrHum:IsA("Player") then
        local char = plrOrHum.Character
        hum = char and char:FindFirstChildOfClass("Humanoid")
    elseif plrOrHum:IsA("Model") then
        hum = plrOrHum:FindFirstChildOfClass("Humanoid")
    end
    if not hum then
        return 0
    end
    local maxHpVal = hum:FindFirstChild("MaxHP", true)
    if maxHpVal and maxHpVal:IsA("ValueBase") then
        local v = tonumber(maxHpVal.Value)
        if v and v > 0 then
            return v
        end
    end
    local raw = tonumber(hum.MaxHealth)
    if raw and raw > 0 then
        return raw
    end
    return 0
end

function State.getPlayerRawPowerValues(plrOrChar)
    if typeof(plrOrChar) ~= "Instance" then
        return nil, nil, nil
    end
    local plr = nil
    local char = nil
    if plrOrChar:IsA("Player") then
        plr = plrOrChar
        char = plrOrChar.Character
    elseif plrOrChar:IsA("Model") then
        char = plrOrChar
    end
    if char then
        local cpVal = char:FindFirstChild("SPTS_CP")
        local mkVal = char:FindFirstChild("SPTS_MK")
        if cpVal and cpVal:IsA("ValueBase") and mkVal and mkVal:IsA("ValueBase") then
            return tonumber(cpVal.Value), tonumber(mkVal.Value), "Character.ValueBase"
        end
        local cpAttr = char:GetAttribute("SPTS_CP")
        local mkAttr = char:GetAttribute("SPTS_MK")
        if cpAttr ~= nil and mkAttr ~= nil then
            return tonumber(cpAttr), tonumber(mkAttr), "Character.Attribute"
        end
        local head = char:FindFirstChild("Head")
        if head then
            local hCp = head:FindFirstChild("SPTS_CP")
            local hMk = head:FindFirstChild("SPTS_MK")
            if hCp and hCp:IsA("ValueBase") and hMk and hMk:IsA("ValueBase") then
                return tonumber(hCp.Value), tonumber(hMk.Value), "Head.ValueBase"
            end
        end
        local hum = char:FindFirstChildOfClass("Humanoid")
        if hum then
            local uCp = hum:FindFirstChild("SPTS_CP")
            local uMk = hum:FindFirstChild("SPTS_MK")
            if uCp and uCp:IsA("ValueBase") and uMk and uMk:IsA("ValueBase") then
                return tonumber(uCp.Value), tonumber(uMk.Value), "Humanoid.ValueBase"
            end
        end
    end
    if plr then
        local pCp = plr:GetAttribute("SPTS_CP")
        local pMk = plr:GetAttribute("SPTS_MK")
        if pCp ~= nil and pMk ~= nil then
            return tonumber(pCp), tonumber(pMk), "Player.Attribute"
        end
    end
    return nil, nil, nil
end

local function normalizeLeaderboardName(raw)
    local clean = string.lower(string.match(tostring(raw or ""), "^%s*(.-)%s*$") or "")
    clean = string.gsub(clean, "^#%d+%s*", "")
    clean = string.gsub(clean, "^%d+[%.%)]%s*", "")
    clean = string.gsub(clean, "^@", "")
    clean = string.match(clean, "^%s*(.-)%s*$") or ""
    return clean
end

local function refreshTotalPowerLeaderboard(now)
    local curNow = tonumber(now) or os.clock()
    if powerIntelCache.lbRefreshedAt > 0 and (curNow - powerIntelCache.lbRefreshedAt) < powerIntelCache.lbIntervalSec then
        return
    end
    local tpMap, tpCount = {}, 0
    local fsMap, fsCount = {}, 0
    local btMap, btCount = {}, 0
    local ppMap, ppCount = {}, 0
    local mainTpCount, mainFsCount, mainBtCount, mainPpCount = 0, 0, 0, 0
    local foundLbFolder = false
    pcall(function()
        local ws = game:GetService("Workspace")
        local lbFolder = ws and ws:FindFirstChild("Leaderboards")
        if not lbFolder then
            return
        end
        foundLbFolder = true

        local function parseScoreLabel(lbl, numRawOnly)
            local okRaw, numRaw = pcall(function()
                return lbl:GetAttribute("NumRaw")
            end)
            if okRaw and type(numRaw) == "number" and numRaw > 0 and numRaw == numRaw and numRaw ~= math.huge then
                return numRaw
            end
            if numRawOnly == true then
                return nil
            end
            local txt = tostring(lbl.Text or "")
            if #txt > 0 then
                local parsed = State.parseShorthand(txt)
                if parsed and parsed > 0 and parsed == parsed and parsed ~= math.huge then
                    return parsed
                end
            end
            return nil
        end

        local function isPaginationControl(desc, stopRoot)
            local cur = desc
            while cur and cur ~= stopRoot do
                local cn = tostring(cur.Name or "")
                if cn == "PageBar" or cn == "DeepPage" or cn == "Prev_Btn" or cn == "Next_Btn" or cn == "Places_Txt" or string.sub(cn, 1, 8) == "FreeTab_" then
                    return true
                end
                cur = cur.Parent
            end
            return false
        end

        local function isPaginationText(rawTxt)
            local s = string.lower(string.match(tostring(rawTxt or ""), "^%s*(.-)%s*$") or "")
            if #s == 0 or s == "<" or s == ">" or s == "loading..." then
                return true
            end
            if string.match(s, "^page%s*%d+") ~= nil
                or string.match(s, "^places%s*%d+%s*%-%s*%d+") ~= nil
                or string.match(s, "^%d+%s*%-%s*%d+$") ~= nil
                or string.match(s, "^no%s+more%s+places") ~= nil
                or string.match(s, "^these%s+places") ~= nil
            then
                return true
            end
            return false
        end

        local function parseContainerInto(root, stopRoot, outMap, outCount, numRawOnly)
            local indexedNames = {}
            local indexedPowers = {}
            local rowNames = {}
            local rowPowers = {}

            local function storeEntry(rawName, pVal)
                if pVal == nil or pVal <= 0 or pVal ~= pVal or pVal == math.huge then
                    return
                end
                local cleanName = normalizeLeaderboardName(rawName)
                if #cleanName > 0 then
                    if outMap[cleanName] == nil then
                        outMap[cleanName] = pVal
                        outCount = outCount + 1
                    elseif pVal > outMap[cleanName] then
                        outMap[cleanName] = pVal
                    end
                end
            end

            for _, desc in ipairs(root:GetDescendants()) do
                if desc:IsA("TextLabel") and (not isPaginationControl(desc, stopRoot)) then
                    local nm = string.lower(tostring(desc.Name or ""))
                    local txt = tostring(desc.Text or "")
                    if not isPaginationText(txt) then
                        local nameIdx = string.match(nm, "^name(%d+)$")
                        local scoreIdx = string.match(nm, "^score(%d+)$")
                        if nameIdx then
                            if #txt > 0 then
                                indexedNames[nameIdx] = txt
                            end
                        elseif scoreIdx then
                            local pVal = parseScoreLabel(desc, numRawOnly)
                            if pVal then
                                indexedPowers[scoreIdx] = pVal
                            end
                        elseif #txt > 0 then
                            local parentKey = desc.Parent
                            if string.find(nm, "name", 1, true) or string.find(nm, "player", 1, true) or string.find(nm, "user", 1, true) then
                                rowNames[parentKey] = txt
                            elseif string.find(nm, "power", 1, true) or string.find(nm, "stat", 1, true) or string.find(nm, "value", 1, true) or string.find(nm, "score", 1, true) then
                                local pVal = parseScoreLabel(desc, numRawOnly)
                                if pVal then
                                    rowPowers[parentKey] = pVal
                                end
                            elseif numRawOnly ~= true then
                                local rawName, rawScore = string.match(txt, "^%s*#?%d*[%.%)]?%s*([^%-:]+)%s*[%-%:]%s*(.+)%s*$")
                                if rawName and rawScore then
                                    local pVal = State.parseShorthand(rawScore)
                                    if pVal and pVal > 0 and pVal == pVal and pVal ~= math.huge then
                                        storeEntry(rawName, pVal)
                                    end
                                end
                            end
                        end
                    end
                end
            end

            for idx, rawName in pairs(indexedNames) do
                local pVal = indexedPowers[idx]
                if pVal then
                    storeEntry(rawName, pVal)
                end
            end
            for parentKey, rawName in pairs(rowNames) do
                local pVal = rowPowers[parentKey]
                if pVal then
                    storeEntry(rawName, pVal)
                end
            end
            return outMap, outCount
        end

        local function parseBoardPart(exactNames, kwA, kwB)
            local outMap = {}
            local outCount = 0
            local part = nil
            for _, ename in ipairs(exactNames) do
                part = lbFolder:FindFirstChild(ename)
                if part then
                    break
                end
            end
            if not part then
                for _, child in ipairs(lbFolder:GetChildren()) do
                    local n = string.lower(tostring(child.Name or ""))
                    local isExcluded = string.find(n, "truegrinder", 1, true)
                        or string.find(n, "puregrind", 1, true)
                        or string.find(n, "time", 1, true)
                    if not isExcluded and ((kwA and string.find(n, kwA, 1, true)) or (kwB and string.find(n, kwB, 1, true))) then
                        part = child
                        break
                    end
                end
            end
            if not part then
                return outMap, 0, false
            end

            local deepPage = part:FindFirstChild("DeepPage", true)
            local isPagedAway = (deepPage ~= nil and deepPage:IsA("GuiObject") and deepPage.Visible == true)

            local sf = part:FindFirstChild("ScrollingFrame", true)
            local root = sf or part
            outMap, outCount = parseContainerInto(root, part, outMap, outCount, false)
            return outMap, outCount, isPagedAway
        end

        local tpPaged, fsPaged, btPaged, ppPaged
        tpMap, tpCount, tpPaged = parseBoardPart({ "TotalPowerLeaderBoardPart", "TotalPowerLeaderboardPart", "TotalPower" }, "totalpower", "total_power")
        fsMap, fsCount, fsPaged = parseBoardPart({ "FistStrengthLeaderBoardPart", "FistStrengthLeaderboardPart", "FistStrength" }, "fiststrength", "fist_strength")
        btMap, btCount, btPaged = parseBoardPart({ "BodyToughnessLeaderBoardPart", "BodyToughnessLeaderboardPart", "BodyToughness" }, "bodytoughness", "body_toughness")
        ppMap, ppCount, ppPaged = parseBoardPart({ "PsychicPowerLeaderBoardPart", "PsychicPowerLeaderboardPart", "PsychicPower" }, "psychicpower", "psychic_power")
        mainTpCount, mainFsCount, mainBtCount, mainPpCount = tpCount, fsCount, btCount, ppCount

        local f2pPart = lbFolder:FindFirstChild("FreeToPlayLeaderBoardPart") or lbFolder:FindFirstChild("FreeToPlayLeaderboardPart")
        if not f2pPart then
            for _, child in ipairs(lbFolder:GetChildren()) do
                local n = string.lower(tostring(child.Name or ""))
                if string.find(n, "freetoplay", 1, true) or string.find(n, "f2p", 1, true) then
                    f2pPart = child
                    break
                end
            end
        end
        if f2pPart then
            local surfaceGui = f2pPart:FindFirstChildWhichIsA("SurfaceGui") or f2pPart:FindFirstChild("SurfaceGui") or f2pPart
            local f2pFrames = {
                { name = "ScrollingFrame", key = "tp" },
                { name = "ScrollingFrame_FS", key = "fs" },
                { name = "ScrollingFrame_BT", key = "bt" },
                { name = "ScrollingFrame_PP", key = "pp" },
            }
            for _, fInfo in ipairs(f2pFrames) do
                local frame = surfaceGui:FindFirstChild(fInfo.name, true)
                if frame then
                    if fInfo.key == "tp" then
                        tpMap, tpCount = parseContainerInto(frame, f2pPart, tpMap, tpCount, true)
                    elseif fInfo.key == "fs" then
                        fsMap, fsCount = parseContainerInto(frame, f2pPart, fsMap, fsCount, true)
                    elseif fInfo.key == "bt" then
                        btMap, btCount = parseContainerInto(frame, f2pPart, btMap, btCount, true)
                    elseif fInfo.key == "pp" then
                        ppMap, ppCount = parseContainerInto(frame, f2pPart, ppMap, ppCount, true)
                    end
                end
            end
        end

        powerIntelCache.lastPaged = { tp = tpPaged == true, fs = fsPaged == true, bt = btPaged == true, pp = ppPaged == true }
    end)
    if not foundLbFolder then
        return
    end
    local totalParsed = tpCount + fsCount + btCount + ppCount
    if totalParsed == 0 then
        powerIntelCache.lbRefreshedAt = curNow - powerIntelCache.lbIntervalSec + 5
        return
    end
    local deepMaps = type(powerIntelCache.deepMaps) == "table" and powerIntelCache.deepMaps or nil
    local function mergeDeepInto(pageMap, pageCount, key)
        local dm = deepMaps and deepMaps[key]
        if type(dm) == "table" then
            for k, v in pairs(dm) do
                if pageMap[k] == nil then
                    pageMap[k] = v
                    pageCount = pageCount + 1
                end
            end
        end
        return pageCount
    end
    tpCount = mergeDeepInto(tpMap, tpCount, "tp")
    fsCount = mergeDeepInto(fsMap, fsCount, "fs")
    btCount = mergeDeepInto(btMap, btCount, "bt")
    ppCount = mergeDeepInto(ppMap, ppCount, "pp")
    powerIntelCache.lbRefreshedAt = curNow
    local prevCounts = type(powerIntelCache.boardCounts) == "table" and powerIntelCache.boardCounts or { tp = 0, fs = 0, bt = 0, pp = 0 }
    local paged = type(powerIntelCache.lastPaged) == "table" and powerIntelCache.lastPaged or {}
    local finalTpCount = powerIntelCache.lbCount or 0
    local finalFsCount = prevCounts.fs or 0
    local finalBtCount = prevCounts.bt or 0
    local finalPpCount = prevCounts.pp or 0
    local prevMain = type(powerIntelCache.mainCounts) == "table" and powerIntelCache.mainCounts or { tp = 0, fs = 0, bt = 0, pp = 0 }
    if (tpCount > 0 and (not paged.tp or mainTpCount >= (prevMain.tp or 0))) or (powerIntelCache.lbCount or 0) == 0 then
        powerIntelCache.lbMap = tpMap
        powerIntelCache.lbCount = tpCount
        finalTpCount = tpCount
        prevMain.tp = mainTpCount
    end
    if (fsCount > 0 and (not paged.fs or mainFsCount >= (prevMain.fs or 0))) or (prevCounts.fs or 0) == 0 then
        powerIntelCache.fsMap = fsMap
        finalFsCount = fsCount
        prevMain.fs = mainFsCount
    end
    if (btCount > 0 and (not paged.bt or mainBtCount >= (prevMain.bt or 0))) or (prevCounts.bt or 0) == 0 then
        powerIntelCache.btMap = btMap
        finalBtCount = btCount
        prevMain.bt = mainBtCount
    end
    if (ppCount > 0 and (not paged.pp or mainPpCount >= (prevMain.pp or 0))) or (prevCounts.pp or 0) == 0 then
        powerIntelCache.ppMap = ppMap
        finalPpCount = ppCount
        prevMain.pp = mainPpCount
    end
    powerIntelCache.mainCounts = prevMain
    powerIntelCache.boardCounts = {
        tp = finalTpCount,
        fs = finalFsCount,
        bt = finalBtCount,
        pp = finalPpCount,
    }
end

function State.stepDeepLeaderboardScan()
    local okCfg, cfgMod = pcall(require, "config")
    if okCfg and type(cfgMod) == "table" and type(cfgMod.get) == "function" then
        if cfgMod.get("lb_deep_page_enabled") == false then
            return false
        end
    end
    local ds = powerIntelCache.deepScan
    if type(ds) ~= "table" then
        return false
    end
    local now = os.clock()
    if now < (ds.cooldownUntil or 0) then
        return false
    end
    if (now - (ds.lastReqAt or 0)) < 3.5 then
        return false
    end
    local boards = { "TP", "FS", "BT", "PP" }
    local boardIdx = math.clamp(tonumber(ds.boardIdx) or 1, 1, #boards)
    local page = math.clamp(tonumber(ds.page) or 2, 2, 5)
    local board = boards[boardIdx]
    local ok = State.fireRemote({ "BoardPage_Request", board, page })
    if not ok then
        return false
    end
    ds.lastReqAt = now
    page = page + 1
    if page > 5 then
        page = 2
        boardIdx = boardIdx + 1
        if boardIdx > #boards then
            boardIdx = 1
            ds.cooldownUntil = now + 300
        end
    end
    ds.boardIdx = boardIdx
    ds.page = page
    return true
end

function State.getLeaderboardBoardCounts()
    local bc = type(powerIntelCache.boardCounts) == "table" and powerIntelCache.boardCounts or {}
    return {
        tp = tonumber(bc.tp) or tonumber(powerIntelCache.lbCount) or 0,
        fs = tonumber(bc.fs) or 0,
        bt = tonumber(bc.bt) or 0,
        pp = tonumber(bc.pp) or 0,
    }
end

function State.getPlayerLeaderboardTag(plr)
    if not plr or typeof(plr) ~= "Instance" then
        return nil
    end
    local okBoard, chatBoard = pcall(function()
        return plr:GetAttribute("ChatTagBoard")
    end)
    local okRank, chatRank = pcall(function()
        return plr:GetAttribute("ChatTagRank")
    end)
    local okWorld, worldRank = pcall(function()
        return plr:GetAttribute("WorldRank")
    end)
    local okVis, tagVis = pcall(function()
        return plr:GetAttribute("Show_TPLbPos_ChatTag")
    end)
    local board = nil
    local place = nil
    if okBoard and type(chatBoard) == "string" and #chatBoard > 0 and okRank and type(chatRank) == "number" and chatRank > 0 then
        board = chatBoard
        place = math.floor(chatRank)
    elseif okWorld and type(worldRank) == "number" and worldRank > 0 then
        board = "TP"
        place = math.floor(worldRank)
    end
    if not place or place < 1 or place > 1000 then
        return nil
    end
    local mod100 = place % 100
    local mod10 = place % 10
    local ord = "th"
    if mod100 < 11 or mod100 > 13 then
        if mod10 == 1 then
            ord = "st"
        elseif mod10 == 2 then
            ord = "nd"
        elseif mod10 == 3 then
            ord = "rd"
        end
    end
    local tierColor = "#B9C8DC"
    if place <= 10 then
        tierColor = "#FF0000"
    elseif place <= 50 then
        tierColor = "#00FFFF"
    elseif place <= 100 then
        tierColor = "#00FF00"
    elseif place <= 250 then
        tierColor = "#BE82FF"
    elseif place <= 500 then
        tierColor = "#FFA53C"
    end
    local resolvedBoard = board or "TP"
    local isTimeBoard = (resolvedBoard == "PG" or resolvedBoard == "GT")
    local labelBoard = (board and #board > 0) and (board .. " ") or ""
    return {
        board = resolvedBoard,
        place = place,
        text = "[" .. labelBoard .. tostring(place) .. ord .. "]",
        tierColor = tierColor,
        tagVisible = (okVis and tagVis == true) or false,
        isTimeBoard = isTimeBoard,
        isPowerBoard = not isTimeBoard,
    }
end

function State.getLeaderboardTagSummary()
    local rankedCount = 0
    local otherRankedCount = 0
    local localTag = State.getPlayerLeaderboardTag(Players.LocalPlayer)
    for _, plr in ipairs(Players:GetPlayers()) do
        local tag = State.getPlayerLeaderboardTag(plr)
        if tag ~= nil then
            rankedCount = rankedCount + 1
            if plr ~= Players.LocalPlayer then
                otherRankedCount = otherRankedCount + 1
            end
        end
    end
    return {
        rankedCount = rankedCount,
        otherRankedCount = otherRankedCount,
        localTag = localTag,
    }
end

function State.getLeaderboardStats(plr)
    if not plr then
        return nil
    end
    refreshTotalPowerLeaderboard(os.clock())
    local lowerName = normalizeLeaderboardName(plr.Name)
    local lowerDisplay = normalizeLeaderboardName(plr.DisplayName)
    local function lookup(map)
        if type(map) ~= "table" then
            return nil
        end
        local v = (#lowerName > 0) and map[lowerName] or nil
        if v == nil and #lowerDisplay > 0 then
            v = map[lowerDisplay]
        end
        return v
    end
    local tp = lookup(powerIntelCache.lbMap)
    local fs = lookup(powerIntelCache.fsMap)
    local bt = lookup(powerIntelCache.btMap)
    local pp = lookup(powerIntelCache.ppMap)
    if tp == nil and fs == nil and bt == nil and pp == nil then
        return nil
    end
    return {
        tp = tp,
        fs = fs,
        bt = bt,
        pp = pp,
    }
end

function State.getLeaderboardPowerCount()
    return powerIntelCache.lbCount or 0
end

function State.estimatePlayerBTFromMaxHp(plrOrChar, realMaxHp)
    local plr = nil
    local char = nil
    if typeof(plrOrChar) == "Instance" then
        if plrOrChar:IsA("Player") then
            plr = plrOrChar
            char = plrOrChar.Character
        elseif plrOrChar:IsA("Model") then
            char = plrOrChar
            pcall(function()
                plr = Players:GetPlayerFromCharacter(char)
            end)
        end
    end
    local maxHp = tonumber(realMaxHp)
    if maxHp == nil then
        maxHp = State.getPlayerRealMaxHp(char or plr)
    end
    if maxHp == nil or maxHp <= 0 or maxHp ~= maxHp or maxHp == math.huge then
        return 0, 10.0
    end

    if (plr ~= nil and plr == LocalPlayer) or (char ~= nil and LocalPlayer ~= nil and char == LocalPlayer.Character) then
        local myBt = tonumber(State.getStat("BT")) or 0
        if myBt > 0 then
            local exactRatio = math.max(10.0, maxHp / myBt)
            return maxHp / exactRatio, exactRatio
        end
    end

    local hpPerBt = 10.0
    local armorSlotCount = 0
    local hasAnyInvAcc = false
    local sumHpBonusPct = 0
    local hasExactBonus = false

    if char then
        local seenSlots = {}
        for _, child in ipairs(char:GetChildren()) do
            local n = child.Name
            if n == "SPTS_InvAcc_Armor"
                or n == "SPTS_InvAcc_Helmet"
                or n == "SPTS_InvAcc_Body"
                or n == "SPTS_InvAcc_Shoulder"
                or n == "SPTS_InvAcc_Leg"
                or n == "SPTS_InvAcc_Hand"
            then
                hasAnyInvAcc = true
                if not seenSlots[n] then
                    seenSlots[n] = true
                    armorSlotCount = armorSlotCount + 1
                end
                local okB, bVal = pcall(function()
                    return child:GetAttribute("HpBonusPct") or child:GetAttribute("MaxHealth")
                end)
                if okB and type(bVal) == "number" and bVal > 0 then
                    sumHpBonusPct = sumHpBonusPct + bVal
                    hasExactBonus = true
                end
            elseif string.sub(n, 1, 12) == "SPTS_InvAcc_" then
                hasAnyInvAcc = true
            end
        end
    end

    if hasExactBonus and sumHpBonusPct > 0 then
        hpPerBt = 10.0 * (1.0 + (sumHpBonusPct / 100.0))
    elseif maxHp >= 1e29 then
        hpPerBt = 100.0
    elseif maxHp >= 1e25 then
        hpPerBt = 85.0
    elseif maxHp >= 1e21 then
        hpPerBt = 73.0
    elseif maxHp >= 1e18 then
        hpPerBt = 55.0
    elseif maxHp >= 1e15 then
        hpPerBt = 35.0
    elseif maxHp >= 1e12 then
        hpPerBt = 22.0
    else
        hpPerBt = (armorSlotCount > 0 or hasAnyInvAcc) and 14.0 or 10.0
    end

    hpPerBt = math.max(hpPerBt, 10.0)
    return maxHp / hpPerBt, hpPerBt
end

function State.getPlayerDecodedPower(plrOrChar)
    local cp, mk = State.getPlayerRawPowerValues(plrOrChar)
    if type(cp) == "number" and type(mk) == "number" and (cp > 0 or mk > 0) and cp == cp and mk == mk and cp ~= math.huge and cp ~= -math.huge and mk ~= math.huge and mk ~= -math.huge then
        local rawLog = cp - (math.sqrt(math.max(mk, 0)) / 24)
        if rawLog == rawLog and rawLog ~= math.huge and rawLog ~= -math.huge then
            local clampedLog = math.clamp(rawLog, -308, 308)
            local estTotalPower = 10 ^ clampedLog
            if estTotalPower == estTotalPower and estTotalPower ~= math.huge and estTotalPower ~= -math.huge then
                return estTotalPower, rawLog, "SPTS_CP/MK"
            end
            return nil, rawLog, "SPTS_CP/MK"
        end
    end
    local plr = nil
    local char = nil
    if typeof(plrOrChar) == "Instance" then
        if plrOrChar:IsA("Player") then
            plr = plrOrChar
            char = plrOrChar.Character
        elseif plrOrChar:IsA("Model") then
            char = plrOrChar
            pcall(function()
                plr = Players:GetPlayerFromCharacter(char)
            end)
        end
    end
    if plr then
        refreshTotalPowerLeaderboard(os.clock())
        local lbTp, lbFs, lbBt, lbPp = nil, nil, nil, nil
        local lowerName = normalizeLeaderboardName(plr.Name)
        local lowerDisplay = normalizeLeaderboardName(plr.DisplayName)
        if #lowerName > 0 then
            lbTp = powerIntelCache.lbMap[lowerName]
            lbFs = powerIntelCache.fsMap and powerIntelCache.fsMap[lowerName] or nil
            lbBt = powerIntelCache.btMap and powerIntelCache.btMap[lowerName] or nil
            lbPp = powerIntelCache.ppMap and powerIntelCache.ppMap[lowerName] or nil
        end
        if lbTp == nil and #lowerDisplay > 0 then
            lbTp = powerIntelCache.lbMap[lowerDisplay]
        end
        if lbFs == nil and #lowerDisplay > 0 and powerIntelCache.fsMap then
            lbFs = powerIntelCache.fsMap[lowerDisplay]
        end
        if lbBt == nil and #lowerDisplay > 0 and powerIntelCache.btMap then
            lbBt = powerIntelCache.btMap[lowerDisplay]
        end
        if lbPp == nil and #lowerDisplay > 0 and powerIntelCache.ppMap then
            lbPp = powerIntelCache.ppMap[lowerDisplay]
        end
        if lbTp ~= nil and lbTp > 0 and lbTp == lbTp and lbTp ~= math.huge then
            return lbTp, math.log10(math.max(lbTp, 1)), "Leaderboard"
        end
        local okInv, invisAttr = pcall(function()
            return plr:GetAttribute("SPTS_Invisible")
        end)
        local invisPP = (okInv and type(invisAttr) == "number" and invisAttr > 0 and invisAttr == invisAttr and invisAttr ~= math.huge) and invisAttr or nil
        if lbFs ~= nil or lbBt ~= nil or lbPp ~= nil then
            local realMaxHp = State.getPlayerRealMaxHp(char or plr)
            local estBT = (lbBt ~= nil and lbBt > 0) and lbBt or State.estimatePlayerBTFromMaxHp(char or plr, realMaxHp)
            local estTP = (lbFs or 0) + (estBT or 0) + math.max(lbPp or 0, invisPP or 0)
            if estTP > 0 and estTP == estTP and estTP ~= math.huge then
                return estTP, math.log10(math.max(estTP, 1)), "Leaderboard(Partial)"
            end
        end
        if invisPP ~= nil then
            local realMaxHp = State.getPlayerRealMaxHp(char or plr)
            local estBT = State.estimatePlayerBTFromMaxHp(char or plr, realMaxHp)
            local estTP = invisAttr + (estBT or 0)
            if estTP > 0 and estTP == estTP and estTP ~= math.huge then
                return estTP, math.log10(math.max(estTP, 1)), "SPTS_Invisible"
            end
        end
    end
    local realMaxHp = State.getPlayerRealMaxHp(char or plr or plrOrChar)
    local estBT = State.estimatePlayerBTFromMaxHp(char or plr or plrOrChar, realMaxHp)
    if estBT and estBT > 0 and estBT == estBT and estBT ~= math.huge then
        return estBT, math.log10(math.max(estBT, 1)), "MaxHP"
    end
    return nil, nil, nil
end

function State.recordObservedPlayerDamage(plr, dmg, kind)
    local uid = nil
    if type(plr) == "number" then
        uid = plr
    elseif typeof(plr) == "Instance" and plr:IsA("Player") then
        uid = plr.UserId
    end
    local d = tonumber(dmg)
    if uid == nil or d == nil or d <= 0 or d ~= d or d == math.huge then
        return false
    end
    local obs = powerIntelCache.observedOffense
    if type(obs) ~= "table" then
        obs = {}
        powerIntelCache.observedOffense = obs
    end
    local now = os.clock()
    local prev = obs[uid]
    local maxDmg = d
    if type(prev) == "table" and (now - (tonumber(prev.at) or 0)) <= 600 then
        maxDmg = math.max(tonumber(prev.maxDmg) or 0, d)
    end
    obs[uid] = {
        maxDmg = maxDmg,
        kind = tostring(kind or "hit"),
        at = now,
    }
    return true
end

function State.getObservedPlayerDamage(plr)
    local uid = nil
    if type(plr) == "number" then
        uid = plr
    elseif typeof(plr) == "Instance" and plr:IsA("Player") then
        uid = plr.UserId
    end
    local obs = powerIntelCache.observedOffense
    if type(obs) ~= "table" then
        return 0, nil, 0
    end
    local now = os.clock()
    for k, entry in pairs(obs) do
        if type(entry) ~= "table" or (now - (tonumber(entry.at) or 0)) > 600 then
            obs[k] = nil
        end
    end
    if uid == nil then
        return 0, nil, 0
    end
    local found = obs[uid]
    if type(found) == "table" then
        return tonumber(found.maxDmg) or 0, found.kind, tonumber(found.at) or 0
    end
    return 0, nil, 0
end

function State.getPlayerPowerIntel(plr)
    if not plr then
        return nil
    end
    local decTp, _, decSource = State.getPlayerDecodedPower(plr)
    local lbStats = State.getLeaderboardStats(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local psTarget = State.getPowerSenseTarget(plr)
    local psActive = v138State.powerSense.active == true
    local maxHp = tonumber(State.getPlayerRealMaxHp(plr)) or 0
    local estBT = tonumber(State.estimatePlayerBTFromMaxHp(plr, maxHp > 0 and maxHp or nil)) or 0
    local observedDmg = State.getObservedPlayerDamage(plr)
    local invisPP = nil
    if typeof(plr) == "Instance" then
        local okInv, invVal = pcall(function()
            return plr:GetAttribute("SPTS_Invisible")
        end)
        if okInv and type(invVal) == "number" and invVal > 0 and invVal == invVal and invVal ~= math.huge then
            invisPP = invVal
        end
    end
    local tp = decTp or (lbStats and lbStats.tp) or nil
    local fs = (lbStats and lbStats.fs) or nil
    local bt = (lbStats and lbStats.bt) or (estBT > 0 and estBT or nil)
    local pp = (lbStats and lbStats.pp) or invisPP or nil
    local myTp = tonumber(State.getStat("TP")) or 0
    local powerRatio = (tp and tp > 0 and myTp > 0) and (tp / myTp) or nil
    local rawMyMaxHp = tonumber(State.getPlayerRealMaxHp(LocalPlayer)) or 0
    local myMaxHp = (rawMyMaxHp > 0) and rawMyMaxHp or ((tonumber(State.getStat("BT")) or 0) * 10)
    local isGlassCannon = (
        (estBT > 0 and (
            (fs ~= nil and fs >= estBT * 5)
            or (tp ~= nil and tp >= estBT * 5)
        ))
        or (observedDmg > 0 and myMaxHp > 0 and observedDmg >= myMaxHp * 0.20)
    ) == true
    local source = decSource or (lbStats and "Leaderboard" or (estBT > 0 and "MaxHP" or "Unknown"))
    return {
        tp = tp,
        fs = fs,
        bt = bt,
        pp = pp,
        estBT = estBT,
        maxHp = maxHp,
        observedDmg = observedDmg,
        lbPlace = lbTag and lbTag.place or nil,
        lbBoard = lbTag and lbTag.board or nil,
        isPowerBoard = lbTag and lbTag.isPowerBoard == true or false,
        powerSenseWeak = (psTarget ~= nil and psTarget.isWeaker ~= false),
        powerSenseActive = psActive,
        invisPP = invisPP,
        powerRatio = powerRatio,
        isGlassCannon = isGlassCannon,
        source = source,
    }
end

function State.getPlayerPowerRatio(plr)
    if not plr then
        return nil
    end
    local theirTP, theirLog = State.getPlayerDecodedPower(plr)
    if theirLog == nil and theirTP == nil then
        return nil
    end
    local myTP = tonumber(State.getStat("TP")) or 0
    local myLog = (myTP > 0 and myTP == myTP and myTP ~= math.huge) and math.log10(myTP) or nil
    if theirLog ~= nil and myLog ~= nil then
        local diff = math.clamp(theirLog - myLog, -30, 30)
        local ratio = 10 ^ diff
        if ratio == ratio and ratio ~= math.huge and ratio ~= -math.huge then
            return ratio
        end
    end
    if theirTP ~= nil and theirTP == theirTP and theirTP ~= math.huge then
        local denom = math.max(myTP, 1)
        local ratio = theirTP / denom
        if ratio == ratio and ratio ~= math.huge and ratio ~= -math.huge then
            return ratio
        end
    end
    return nil
end

function State.getPlayerReputation(plr)
    if not plr then
        return 0
    end
    local okAttr, attr = pcall(function()
        return plr:GetAttribute("Reputation")
    end)
    if okAttr and type(attr) == "number" then
        return attr
    end
    local ls = plr:FindFirstChild("leaderstats")
    local st = ls and ls:FindFirstChild("Status")
    if st then
        if type(st.Value) == "number" then
            return st.Value
        end
        local txt = string.lower(tostring(st.Value or ""))
        if STATUS_REP_FALLBACK[txt] ~= nil then
            return STATUS_REP_FALLBACK[txt]
        end
        if string.find(txt, "villain", 1, true)
            or string.find(txt, "criminal", 1, true)
            or string.find(txt, "lawbreaker", 1, true)
            or string.find(txt, "devil", 1, true)
        then
            return -100
        end
        if string.find(txt, "hero", 1, true)
            or string.find(txt, "guard", 1, true)
            or string.find(txt, "protect", 1, true)
        then
            return 100
        end
        if string.find(txt, "innocent", 1, true) then
            return 0
        end
    end
    return 0
end

function State.getEffectiveMaxHp()
    local realMax = State.getPlayerRealMaxHp(State.getHumanoid())
    if realMax > 0 then
        return realMax
    end
    return State.getStat("BT") * 10
end

function State.getDamageMultiplier()
    local ok, raw = pcall(function()
        return LocalPlayer and LocalPlayer:GetAttribute("GuideDamageBonus")
    end)
    local bonus = (ok and tonumber(raw)) or 0
    return (math.max(bonus, 0) / 100) + 1
end

function State.getMirroredSkins()
    local copy = {}
    for k, v in pairs(mirroredSkins) do
        copy[k] = v
    end
    return copy
end

-- --- Live ClientPlrData Resolution ---
local function parseGuiLabelNumber(obj, stripPrefixPattern)
    if not obj then
        return nil
    end
    local text = obj.Text
    if type(text) ~= "string" or #text == 0 then
        return nil
    end
    if stripPrefixPattern then
        text = string.gsub(text, stripPrefixPattern, "")
    end
    return extractTrailingNumberToken(text)
end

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
            local parsed = parseGuiLabelNumber(gemLbl)
            if parsed and parsed >= 0 then
                cachedGuiStats.Tokens = parsed
            end
        end
        local shardBtn = sg:FindFirstChild("CurrentShardImgBtn")
        if shardBtn then
            local shardLbl = shardBtn:FindFirstChild("AmountTxtBtn", true)
                or shardBtn:FindFirstChildWhichIsA("TextLabel", true)
                or shardBtn:FindFirstChildWhichIsA("TextButton", true)
                or (shardBtn:IsA("TextButton") and shardBtn)
            local parsed = parseGuiLabelNumber(shardLbl)
            if parsed and parsed >= 0 then
                cachedGuiStats.Shards = parsed
            end
        end
        local mqf = sg:FindFirstChild("MainQuestFrame")
        if mqf then
            cachedGuiStats.MainQuestVisible = mqf.Visible == true
            local titleLbl = mqf:FindFirstChild("TitleTxt", true) or mqf:FindFirstChildWhichIsA("TextLabel", true)
            if titleLbl and type(titleLbl.Text) == "string" and #titleLbl.Text > 0 then
                cachedGuiStats.MainQuestText = titleLbl.Text
            end
        end
    end
    local mf = sg and sg:FindFirstChild("MenuFrame")
    if mf then
        local invFrame = mf:FindFirstChild("InventoryFrame")
        local shardFrame = invFrame and invFrame:FindFirstChild("ShardFrame")
        local amtTxt = shardFrame and shardFrame:FindFirstChild("Amount_txt")
        local parsedInvShard = parseGuiLabelNumber(amtTxt)
        if parsedInvShard and parsedInvShard >= 0 and (cachedGuiStats.Shards == nil or parsedInvShard > 0) then
            cachedGuiStats.Shards = parsedInvShard
        end
    end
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
                local parsed = parseGuiLabelNumber(obj)
                if parsed and parsed >= 0 then
                    cachedGuiStats[statKey] = parsed
                    break
                end
            end
        end
    end
    local multiMap = {
        Multi_FS = "FSMultiplierTxt",
        Multi_BT = "BTMultiplierTxt",
        Multi_PP = "PPMultiplierTxt",
        Multi_MS = "MSMultiplierTxt",
        Multi_JF = "JFMultiplierTxt",
    }
    for multiKey, childName in pairs(multiMap) do
        local obj = info:FindFirstChild(childName, true)
        if obj and obj:IsA("TextLabel") then
            local parsed = parseGuiLabelNumber(obj, "^%s*[xX]")
            if parsed and parsed > 0 then
                cachedGuiStats[multiKey] = parsed
            end
        end
    end
    local rankObj = info:FindFirstChild("RankTxt", true)
    if rankObj and rankObj:IsA("TextLabel") and type(rankObj.Text) == "string" then
        local rText = string.match(string.gsub(rankObj.Text, "^%s*Rank%s*:%s*", ""), "^%s*(.-)%s*$")
        if rText and #rText > 0 then
            cachedGuiStats.Rank = rText
        end
    end
    local statusObj = info:FindFirstChild("StatusTxt", true)
    if statusObj and statusObj:IsA("TextLabel") and type(statusObj.Text) == "string" then
        local sText = string.match(string.gsub(statusObj.Text, "^%s*Status%s*:%s*", ""), "^%s*(.-)%s*$")
        if sText and #sText > 0 then
            cachedGuiStats.Status = sText
        end
    end
    local killedObj = info:FindFirstChild("KilledTxt", true)
    if killedObj and killedObj:IsA("TextLabel") and type(killedObj.Text) == "string" then
        local innoStr = string.match(killedObj.Text, "Innocents?%s+Killed%s*:%s*([^,]+)")
        local vilStr = string.match(killedObj.Text, "Villains?%s+Killed%s*:%s*([^,]+)")
        local heroStr = string.match(killedObj.Text, "Heroes?%s+Killed%s*:%s*([^,]+)")
        local innoNum = innoStr and extractTrailingNumberToken(innoStr) or nil
        local vilNum = vilStr and extractTrailingNumberToken(vilStr) or nil
        local heroNum = heroStr and extractTrailingNumberToken(heroStr) or nil
        if innoNum then
            cachedGuiStats.InnocentKilled = innoNum
        end
        if vilNum then
            cachedGuiStats.VillainKilled = vilNum
        end
        if heroNum then
            cachedGuiStats.HeroKilled = heroNum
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

function State.isDataDesynced()
    local data = State.getClientData()
    local fb = readGuiFallback()
    local guiHasProgress = (fb.FS or 0) > 0
        or (fb.BT or 0) > 0
        or (fb.Rank ~= nil and fb.Rank ~= "Innocent" and fb.Rank ~= "Unknown")
    if not guiHasProgress then
        return false
    end
    if type(data) ~= "table" then
        return true
    end
    return data.FistStrength == nil and data.BodyToughness == nil and data.QuestData == nil
end

function State.getServerMovementStats()
    local data = State.getClientData()
    local m = mirroredData
    local hum = State.getHumanoid()
    local eqW = (type(data) == "table" and tonumber(data.EquippedWeight))
        or tonumber(m.EquippedWeight)
        or 0
    local ws = (type(data) == "table" and tonumber(data.WalkSpeed))
        or tonumber(m.WalkSpeed)
        or (hum and tonumber(hum.WalkSpeed))
        or 16
    local jp = (type(data) == "table" and tonumber(data.JumpPower))
        or tonumber(m.JumpPower)
        or (hum and tonumber(hum.JumpPower))
        or 50
    return eqW, ws, jp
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
        local gangId = tonumber(gangVal.Id)
        local info = type(gangVal.Info) == "table" and gangVal.Info or nil
        local name = (info and info.GangName) or gangVal.Name or gangVal.GangName or gangVal.Tag
        if (gangId == nil or gangId > 0) and type(name) == "string" and #name > 0 then
            gangName = name
            inSquad = true
        elseif gangId and gangId > 0 then
            gangName = "Squad #" .. tostring(gangId)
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
    local now = os.clock()
    if (powerIntelCache.rankInfoFailedAt or 0) > 0 and (now - powerIntelCache.rankInfoFailedAt) < 15.0 then
        return nil
    end
    local ok, tbl = pcall(function()
        local ps = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
        local ls = ps and ps:FindFirstChild("LocalScript")
        local rcMod = (ls and ls:FindFirstChild("ClientRemoteController_Module"))
            or (ps and ps:FindFirstChild("ClientRemoteController_Module", true))
        if not rcMod then
            return nil
        end
        local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
        local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
        local prevId = nil
        if type(getter) == "function" then
            local okId, id = pcall(getter)
            if okId and type(id) == "number" then
                prevId = id
            end
        end
        local okReq, rc = pcall(require, rcMod)
        if type(setter) == "function" and prevId ~= nil then
            pcall(setter, prevId)
        end
        if not okReq then
            return nil
        end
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
        powerIntelCache.rankInfoFailedAt = 0
        return tbl
    end
    powerIntelCache.rankInfoFailedAt = now
    return nil
end

function State.getRankNumber()
    local data = State.getClientData()
    if type(data) == "table" and data.Rank ~= nil then
        return tonumber(data.Rank) or 0
    end
    if mirroredData.Rank ~= nil then
        return tonumber(mirroredData.Rank) or 0
    end
    return 0
end

local function resolveRankFromValue(rawRank)
    if rawRank == nil then
        return nil
    end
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
    return nil
end

function State.getRankName()
    local data = State.getClientData()
    local resolved = (type(data) == "table" and resolveRankFromValue(data.Rank))
        or resolveRankFromValue(mirroredData.Rank)
    if resolved then
        return resolved
    end
    local fb = readGuiFallback()
    if type(fb.Rank) == "string" and #fb.Rank > 0 then
        return fb.Rank
    end
    return type(data) == "table" and "Innocent" or "Unknown"
end

function State.getNextRankReqs()
    local rankNum = State.getRankNumber()
    local nextNum = rankNum + 1
    local rankInfo = resolveRankInfoTable()
    if type(rankInfo) ~= "table" then
        return nil
    end
    local curEntry = rankInfo[rankNum] or rankInfo[tostring(rankNum)]
    local nextEntry = rankInfo[nextNum] or rankInfo[tostring(nextNum)]
    if type(nextEntry) ~= "table" then
        return nil
    end
    local reqTbl = (type(curEntry) == "table" and type(curEntry.NextRankReq) == "table" and curEntry.NextRankReq)
        or (type(nextEntry.NextRankReq) == "table" and nextEntry.NextRankReq)
        or nextEntry.Req
        or nextEntry
    return {
        nextRankNum = nextNum,
        nickname = tostring(nextEntry.Nickname or ("Rank #" .. tostring(nextNum))),
        req = reqTbl,
        raw = nextEntry,
    }
end

function State.getNextRankProgress()
    local nr = State.getNextRankReqs()
    if type(nr) ~= "table" or type(nr.req) ~= "table" then
        return nil
    end
    local tpCur = tonumber(State.getStat("TP")) or 0
    local tpReq = tonumber(nr.req.TotalPower or nr.req.TP) or 0
    local tpMet = (tpReq <= 0) or (tpCur >= tpReq)
    local aliveCurMin = tonumber(State.getStat("AliveTime")) or 0
    local aliveReqMin = tonumber(nr.req.AliveTime) or 0
    local aliveRemMin = math.max(0, aliveReqMin - aliveCurMin)
    local alivePct = (aliveReqMin > 0) and math.clamp((aliveCurMin / aliveReqMin) * 100, 0, 100) or 100
    local waitingAliveOnly = (tpMet == true) and (aliveReqMin > 0) and (aliveCurMin < aliveReqMin)
    return {
        nextRankNum = nr.nextRankNum,
        nickname = nr.nickname,
        tpCur = tpCur,
        tpReq = tpReq,
        tpMet = tpMet,
        aliveCurMin = aliveCurMin,
        aliveReqMin = aliveReqMin,
        aliveRemMin = aliveRemMin,
        alivePct = alivePct,
        waitingAliveOnly = waitingAliveOnly,
    }
end

local function readRankTokenPerMinDirect()
    local rt = v138State.rankTokens
    if rt.loaded == true and (tonumber(rt.effectivePerMin) or 0) > 0 then
        return math.floor(rt.effectivePerMin + 0.5)
    end
    local okGui, guiPerMin = pcall(function()
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        local sg = pg and pg:FindFirstChild("ScreenGui")
        local btn = sg and sg:FindFirstChild("CurrentGemImgBtn")
        local info = btn and btn:FindFirstChild("InfoTxt")
        if info and info:IsA("TextLabel") and type(info.Text) == "string" and #info.Text > 0 then
            local plain = string.gsub(info.Text, "<[^>]+>", "")
            local rawNum = string.match(plain, "%+([%d,]+)%s+every%s+minute")
            if rawNum then
                local cleaned = string.gsub(rawNum, ",", "")
                local parsed = tonumber(cleaned)
                if parsed and parsed > 0 then
                    return math.floor(parsed + 0.5)
                end
            end
        end
        return nil
    end)
    if okGui and guiPerMin and guiPerMin > 0 then
        return guiPerMin
    end
    local rankNum = State.getRankNumber()
    local rankInfo = resolveRankInfoTable()
    if type(rankInfo) == "table" then
        local entry = rankInfo[rankNum] or rankInfo[tostring(rankNum)]
        if type(entry) == "table" then
            local direct = tonumber(entry.TokenPerMin or entry.TokensPerMin or entry.GiveToken or entry.Tokens)
            if direct and direct > 0 then
                return direct
            end
        end
    end
    return 0
end

function State.getRankTokenPerMin()
    local direct = readRankTokenPerMinDirect()
    if direct > 0 then
        return direct
    end
    local rt = v138State.rankTokens
    if rt.inRankTokenLookup == true then
        return 0
    end
    rt.inRankTokenLookup = true
    local okSteady, steadyPerSec = pcall(State.getSteadyTokenRatePerSec)
    rt.inRankTokenLookup = false
    if okSteady and type(steadyPerSec) == "number" and steadyPerSec > 0 then
        return math.floor(steadyPerSec * 60 + 0.5)
    end
    return 0
end

local HERO_REP_TIERS = {
    { tier = 1, title = "Protector", req = 1 },
    { tier = 2, title = "Guardian", req = 10 },
    { tier = 3, title = "Superhero", req = 40 },
    { tier = 4, title = "Punisher", req = 100 },
    { tier = 5, title = "Lightbringer", req = 200 },
    { tier = 6, title = "Saint", req = 300 },
    { tier = 7, title = "Paragon", req = 400 },
    { tier = 8, title = "Lionheart", req = 500 },
    { tier = 9, title = "Chosen One", req = 600 },
    { tier = 10, title = "Liberator", req = 800 },
    { tier = 11, title = "One With Glory", req = 1000 },
    { tier = 12, title = "Wonderbringer", req = 1500 },
    { tier = 13, title = "Benefactor", req = 2000 },
    { tier = 14, title = "Executioner", req = 2500 },
    { tier = 15, title = "Morningstar", req = 3500 },
    { tier = 16, title = "Flames of Fire", req = 5000 },
    { tier = 17, title = "Blinding Lights", req = 7500 },
    { tier = 18, title = "Peace Dominion", req = 10000 },
    { tier = 19, title = "Constellations", req = 20000 },
    { tier = 20, title = "Supreme Unknown", req = 30000 },
    { tier = 21, title = "Eternal Life", req = 50000 },
    { tier = 22, title = "Savior of Worlds", req = 100000 },
}
State.HERO_REP_TIERS = HERO_REP_TIERS

local function inferRepTierFromStatus(statusOverride)
    local statusLow = string.lower(tostring(statusOverride ~= nil and statusOverride or State.getStat("Status") or ""))
    if statusLow ~= "" then
        for i = #HERO_REP_TIERS, 1, -1 do
            local entry = HERO_REP_TIERS[i]
            if string.find(statusLow, string.lower(entry.title), 1, true) then
                return entry.tier
            end
        end
        if string.find(statusLow, "legend", 1, true) then
            return 5
        elseif string.find(statusLow, "hero", 1, true) then
            return 3
        elseif string.find(statusLow, "devilish", 1, true) then
            return -5
        elseif string.find(statusLow, "supervillain", 1, true) then
            return -4
        elseif string.find(statusLow, "villain", 1, true) then
            return -3
        elseif string.find(statusLow, "criminal", 1, true) then
            return -2
        elseif string.find(statusLow, "lawbreaker", 1, true) then
            return -1
        end
    end
    local repNum = tonumber(State.getStat("Reputation")) or tonumber(State.getStat("Rep")) or 0
    if repNum > 0 then
        for i = #HERO_REP_TIERS, 1, -1 do
            if repNum >= HERO_REP_TIERS[i].req then
                return HERO_REP_TIERS[i].tier
            end
        end
    end
    return 0
end
State.inferRepTierFromStatus = inferRepTierFromStatus

local function buildHeroNextTierFields(tier)
    local curRep = math.max(0, tonumber(State.getStat("Reputation")) or tonumber(State.getStat("Rep")) or 0)
    local curEntry = (tier >= 1 and tier <= #HERO_REP_TIERS) and HERO_REP_TIERS[tier] or nil
    local nextEntry = (tier >= 0 and tier < #HERO_REP_TIERS) and HERO_REP_TIERS[tier + 1] or nil
    local nextRepReq = nextEntry and nextEntry.req or nil
    local repNeeded = nextRepReq and math.max(0, nextRepReq - curRep) or 0
    return curEntry and curEntry.title or nil, nextEntry and nextEntry.title or nil, nextRepReq, repNeeded
end

function State.getReputationBonusInfo()
    local rt = v138State.rankTokens
    if rt.loaded == true and (tonumber(rt.repTier) or 0) ~= 0 then
        local tier = tonumber(rt.repTier) or 0
        local perTier = tonumber(rt.repBonusPerTier) or (tier > 0 and 0.05 or 0.10)
        local side = tier > 0 and "Good" or "Bad"
        local bonusPct = math.floor(math.abs(tier) * perTier * 100 + 0.5)
        local text = tier > 0
            and string.format("+%d%% Tokens/min (Tier %d)", bonusPct, tier)
            or string.format("+%d%% PvP DMG/MaxHP/DEF (Tier %d)", bonusPct, math.abs(tier))
        local title, nextTitle, nextRepReq, repNeeded = buildHeroNextTierFields(tier)
        return {
            text = text,
            source = "server",
            side = side,
            tier = tier,
            maxTier = #HERO_REP_TIERS,
            title = title,
            nextTitle = nextTitle,
            nextRepReq = nextRepReq,
            repNeeded = repNeeded,
            bonusPct = bonusPct,
        }
    end
    local guiText = nil
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local mf = sg and sg:FindFirstChild("MenuFrame")
    local inf = mf and mf:FindFirstChild("InfoFrame")
    local card = inf and inf:FindFirstChild("RepBonus_Card")
    local txtLbl = card and card:FindFirstChild("RepBonus_Txt")
    if txtLbl and txtLbl:IsA("TextLabel") and type(txtLbl.Text) == "string" and #txtLbl.Text > 0 then
        guiText = txtLbl.Text
    end
    local inferredTier = inferRepTierFromStatus()
    if inferredTier ~= 0 then
        local side = inferredTier > 0 and "Good" or "Bad"
        local bonusPct = math.abs(inferredTier) * (inferredTier > 0 and 5 or 10)
        local text = guiText or (inferredTier > 0
            and string.format("+%d%% Tokens/min (Tier %d)", bonusPct, inferredTier)
            or string.format("+%d%% PvP DMG/MaxHP/DEF (Tier %d)", bonusPct, math.abs(inferredTier)))
        local title, nextTitle, nextRepReq, repNeeded = buildHeroNextTierFields(inferredTier)
        return {
            text = text,
            source = "status_inferred",
            side = side,
            tier = inferredTier,
            maxTier = #HERO_REP_TIERS,
            title = title,
            nextTitle = nextTitle,
            nextRepReq = nextRepReq,
            repNeeded = repNeeded,
            bonusPct = bonusPct,
        }
    end
    if guiText ~= nil then
        return {
            text = guiText,
            source = "gui",
            side = (string.find(string.lower(guiText), "token", 1, true) ~= nil) and "Good" or "Bad",
            tier = 0,
            bonusPct = 0,
        }
    end
    local rep = tonumber(State.getStat("Reputation")) or 0
    if rep > 0 then
        return { text = "+5% Tokens/min per title", source = "rule", side = "Good", tier = 0, bonusPct = 0 }
    elseif rep < 0 then
        return { text = "+10% PvP DMG/MaxHP/DEF per title", source = "rule", side = "Bad", tier = 0, bonusPct = 0 }
    end
    return { text = "None", source = "none", side = "Neutral", tier = 0, bonusPct = 0 }
end

function State.getPendingTokenGift()
    return tonumber(v138State.tokenGift.pendingAmount) or 0
end

function State.setUiHopHold(active)
    State.uiHopHoldActive = (active == true)
end

function State.isUiHopHoldActive()
    return State.uiHopHoldActive == true or State.isUiOpen == true
end

function State.getHeroRepBreakdown()
    local curRep = math.max(0, tonumber(State.getStat("Reputation")) or tonumber(State.getStat("Rep")) or 0)
    local maxTier = #HERO_REP_TIERS
    local tier = 0
    local info = State.getReputationBonusInfo()
    if type(info) == "table" and info.side == "Good" and (tonumber(info.tier) or 0) > 0 then
        tier = math.clamp(math.floor(tonumber(info.tier) or 0), 0, maxTier)
    elseif curRep > 0 then
        for i = maxTier, 1, -1 do
            if curRep >= HERO_REP_TIERS[i].req then
                tier = HERO_REP_TIERS[i].tier
                break
            end
        end
    end
    local curEntry = (tier >= 1 and tier <= maxTier) and HERO_REP_TIERS[tier] or nil
    local nextEntry = (tier >= 0 and tier < maxTier) and HERO_REP_TIERS[tier + 1] or nil
    local nextRepReq = nextEntry and nextEntry.req or nil
    local repNeeded = nextRepReq and math.max(0, nextRepReq - curRep) or 0
    local bonusPct = tier * 5
    local nextBonusPct = nextEntry and (nextEntry.tier * 5) or bonusPct
    local upcomingTiers = {}
    for i = tier + 1, maxTier do
        local e = HERO_REP_TIERS[i]
        table.insert(upcomingTiers, {
            tier = e.tier,
            title = e.title,
            req = e.req,
            repNeeded = math.max(0, e.req - curRep),
            bonusPct = e.tier * 5,
        })
    end
    return {
        tier = tier,
        maxTier = maxTier,
        title = curEntry and curEntry.title or "None",
        nextTitle = nextEntry and nextEntry.title or nil,
        curRep = curRep,
        nextRepReq = nextRepReq,
        repNeeded = repNeeded,
        estKillsToNext = math.ceil(repNeeded),
        bonusPct = bonusPct,
        nextBonusPct = nextBonusPct,
        upcomingTiers = upcomingTiers,
    }
end

function State.getPendingTokenGiftInfo()
    local tg = v138State.tokenGift
    return {
        amount = tonumber(tg.pendingAmount) or 0,
        kind = tg.kind,
        breakdown = tg.breakdown,
        claimed = tg.claimed == true,
        lastOfferAt = tonumber(tg.lastOfferAt) or 0,
        lastClaimedAt = tonumber(tg.lastClaimedAt) or 0,
    }
end

function State.setGuardianShatterHandler(fn)
    v138State.guardian.onShatter = (type(fn) == "function") and fn or nil
end

function State.setResistanceHandler(fn)
    v138State.resistanceHandler = type(fn) == "function" and fn or nil
end

function State.getGuardianInfo()
    local g = v138State.guardian
    local now = os.clock()
    local activeCount = 0
    for uid, entry in pairs(g.activeLinks) do
        if (not entry) or (now - (tonumber(entry.seenAt) or 0)) > 120 or (not entry.guardian) or (not entry.guardian.Parent) then
            g.activeLinks[uid] = nil
        else
            activeCount = activeCount + 1
        end
    end
    return {
        unlocked = g.unlocked == true,
        guardingName = g.guardingName,
        guardedByName = g.guardedByName,
        guardedByList = g.guardedByList,
        mission1Pts = tonumber(g.mission1Pts) or 0,
        mission1Goal = math.max(1, tonumber(g.mission1Goal) or 500),
        mission2Min = tonumber(g.mission2Min) or 0,
        mission2Goal = math.max(1, tonumber(g.mission2Goal) or 300),
        powerSenseUnlocked = g.powerSenseUnlocked == true,
        activeLinkCount = activeCount,
        lastHitAt = g.lastHitAt,
        lastShatterAt = g.lastShatterAt,
    }
end

function State.getPlayerGuardian(plr)
    if not plr then
        return nil
    end
    local uid = plr.UserId
    if uid == nil then
        return nil
    end
    local links = v138State.guardian.activeLinks
    local now = os.clock()
    for keyUid, entry in pairs(links) do
        if (not entry) or (now - (tonumber(entry.seenAt) or 0)) > 120 or (not entry.guardian) or (not entry.guardian.Parent) then
            links[keyUid] = nil
        end
    end
    local found = links[uid]
    if found and found.guardian and found.guardian.Parent then
        return found.guardian
    end
    return nil
end

function State.getPowerSenseInfo()
    local ps = v138State.powerSense
    local count = 0
    for plr, entry in pairs(ps.targets) do
        local alpha = type(entry) == "table" and tonumber(entry.alpha) or tonumber(entry)
        if plr and plr.Parent and (alpha or 0) > 0 then
            count = count + 1
        end
    end
    return {
        active = ps.active == true,
        count = count,
    }
end

function State.setPowerSenseTarget(plr, data)
    if typeof(plr) ~= "Instance" or not plr:IsA("Player") then
        return false
    end
    local ps = v138State.powerSense
    if data == nil then
        ps.targets[plr] = nil
        return true
    end
    if type(data) == "table" then
        ps.targets[plr] = {
            alpha = math.clamp(tonumber(data.alpha) or 0, 0, 1),
            isWeaker = data.isWeaker ~= false,
            power = tonumber(data.power) or nil,
            updatedAt = tonumber(data.updatedAt) or os.clock(),
            source = tostring(data.source or "power_sense"),
        }
    else
        local a = tonumber(data) or 0
        if a <= 0 then
            ps.targets[plr] = nil
        else
            ps.targets[plr] = {
                alpha = math.clamp(a, 0, 1),
                isWeaker = true,
                updatedAt = os.clock(),
                source = "power_sense",
            }
        end
    end
    return true
end

function State.getPowerSenseTarget(plr)
    local ps = v138State.powerSense
    if not plr then
        return nil
    end
    local entry = ps.targets[plr]
    if entry == nil then
        return nil
    end
    if type(entry) == "table" then
        if (tonumber(entry.alpha) or 0) <= 0 and (tonumber(entry.power) or 0) <= 0 then
            return nil
        end
        return entry
    end
    local num = tonumber(entry)
    if num and num > 0 then
        return {
            alpha = math.clamp(num, 0, 1),
            isWeaker = true,
            updatedAt = 0,
            source = "power_sense",
        }
    end
    return nil
end

function State.getPowerSenseAlpha(plr)
    local ps = v138State.powerSense
    if ps.active ~= true or not plr then
        return nil
    end
    local entry = ps.targets[plr]
    local alpha = type(entry) == "table" and tonumber(entry.alpha) or tonumber(entry)
    if alpha and alpha > 0 then
        return alpha
    end
    return nil
end

function State.getMultiplierBreakdown(statCode)
    local stat = tostring(statCode or "")
    local multKey = stat .. "Multiplier"
    local paidKey = stat .. "MultiPaid"
    local priceKey = "Next_" .. stat .. "Multiplier_Price"
    local nextKey = "Next_" .. stat .. "Multiplier_Multi"
    local rawBase, rawPaid, rawPrice, rawNext = nil, nil, nil, nil
    local liveData = State.getClientData()
    local liveInv = (type(liveData) == "table" and type(liveData.Inventory) == "table") and liveData.Inventory or nil
    if liveInv ~= nil then
        rawPaid = liveInv[paidKey] or 0
    end
    for _, cand in ipairs({ liveData, mirroredData }) do
        if type(cand) == "table" then
            local inv = type(cand.Inventory) == "table" and cand.Inventory or nil
            if rawBase == nil then
                rawBase = (inv and inv[multKey] ~= nil) and inv[multKey] or cand[multKey]
            end
            if rawPaid == nil and liveInv == nil then
                rawPaid = (inv and inv[paidKey] ~= nil) and inv[paidKey] or cand[paidKey]
            end
            if rawPrice == nil then
                rawPrice = (cand[priceKey] ~= nil) and cand[priceKey] or (inv and inv[priceKey] or nil)
            end
            if rawNext == nil then
                rawNext = (cand[nextKey] ~= nil) and cand[nextKey] or (inv and inv[nextKey] or nil)
            end
        end
    end
    local function parseMultiNum(v, fallback)
        if type(v) == "number" then
            return v
        elseif type(v) == "string" then
            local stripped = string.gsub(v, "[%s,]", "")
            local direct = tonumber(stripped)
            if direct ~= nil then
                return direct
            end
            return State.parseShorthand(v)
        end
        return fallback
    end
    local parsedBase = parseMultiNum(rawBase, 1)
    local base = (parsedBase and parsedBase > 0) and parsedBase or 1
    local paid = math.max(0, parseMultiNum(rawPaid, 0) or 0)
    local fullPrice = parseMultiNum(rawPrice, 0) or 0
    local nextMulti = parseMultiNum(rawNext, 0) or 0
    local paidRatio = 0
    local effectiveMulti = base
    local remainingPrice = (fullPrice > 0 and fullPrice < math.huge) and fullPrice or 0
    if paid > 0 and fullPrice > 0 and fullPrice < math.huge and nextMulti > base then
        paidRatio = math.clamp(paid / fullPrice, 0, 1)
        effectiveMulti = base + (nextMulti - base) * paidRatio
        remainingPrice = math.max(0, fullPrice - paid)
    end
    return {
        base = base,
        nextMulti = nextMulti,
        fullPrice = fullPrice,
        paid = paid,
        remainingPrice = remainingPrice,
        effectiveMulti = effectiveMulti,
        paidRatio = paidRatio,
        isPartial = (paid > 0 and remainingPrice > 0 and nextMulti > base),
        isMaxed = (fullPrice >= 1e30 or (nextMulti > 0 and nextMulti <= base)),
    }
end

function State.getMultiplier(statCode)
    local stat = tostring(statCode or "")
    local key = stat .. "Multiplier"
    local hasKey = false
    for _, src in ipairs({ State.getClientData(), mirroredData }) do
        if type(src) == "table" then
            local inv = type(src.Inventory) == "table" and src.Inventory or nil
            if (inv and inv[key] ~= nil) or src[key] ~= nil then
                hasKey = true
                break
            end
        end
    end
    if hasKey then
        local bd = State.getMultiplierBreakdown(stat)
        return bd.effectiveMulti
    end
    local fb = readGuiFallback()
    local fbVal = fb["Multi_" .. stat]
    return tonumber(fbVal) or 1
end

function State.formatDuration(seconds)
    local sec = tonumber(seconds)
    if not sec or sec ~= sec or sec == math.huge or sec == -math.huge then
        return "Calculating..."
    end
    if sec < 0 then
        sec = 0
    end
    if sec < 60 then
        return "<1m"
    end
    local totalSec = math.floor(sec + 0.5)
    local mins = math.floor(totalSec / 60)
    local remSec = totalSec % 60
    if mins < 60 then
        if remSec > 0 then
            return string.format("%dm %ds", mins, remSec)
        end
        return string.format("%dm", mins)
    end
    local hours = math.floor(mins / 60)
    local remMin = mins % 60
    if hours < 24 then
        return string.format("%dh %dm", hours, remMin)
    end
    local days = math.floor(hours / 24)
    local remH = hours % 24
    if days > 99 then
        return ">99d"
    end
    return string.format("%dd %dh", days, remH)
end

function State.computeETA(currentVal, targetVal, ratePerHour)
    local cur = tonumber(currentVal) or 0
    local tgt = tonumber(targetVal) or 0
    if tgt <= 0 or cur >= tgt then
        return "Done"
    end
    local rate = tonumber(ratePerHour) or 0
    if rate <= 0 or rate ~= rate or rate == math.huge or rate == -math.huge then
        return "Calculating..."
    end
    local remSec = ((tgt - cur) / rate) * 3600
    local formatted = State.formatDuration(remSec)
    if formatted == "<1m" or formatted == "Calculating..." or formatted == ">99d" then
        return formatted
    end
    return "~" .. formatted
end

local STAT_FIELD_MAP = {
    FS = "FistStrength",
    BT = "BodyToughness",
    PP = "PsychicPower",
    MS = "MovementSpeed",
    JF = "JumpForce",
}

local function extractShardCount(src)
    if type(src) ~= "table" then
        return nil
    end
    local items = src.Items
    if type(items) == "table" then
        local sh = items.Shard or items.Shards
        if type(sh) == "number" then
            return sh
        elseif type(sh) == "table" then
            return tonumber(sh.Amount or sh.Count or sh.Value)
        end
    end
    return tonumber(src.Shards)
end

local function extractFromSource(src, key)
    if type(src) ~= "table" then
        return nil
    end
    local mapped = STAT_FIELD_MAP[key]
    if mapped then
        return tonumber(src[mapped])
    end
    if key == "Tokens" then
        local rawTok = src.Token
        if rawTok == nil then
            rawTok = src.Tokens
        end
        return rawTok ~= nil and tonumber(rawTok) or nil
    elseif key == "Shards" then
        return extractShardCount(src)
    elseif key == "MainQuestNo" then
        local qd = src.QuestData
        local mq = type(qd) == "table" and qd.MainQuest or nil
        return type(mq) == "table" and tonumber(mq.No) or nil
    elseif key == "AliveTime" then
        return tonumber(src.AliveTime)
    elseif key == "Reputation" then
        return tonumber(src.Reputation)
    elseif key == "Status" then
        return (type(src.Status) == "string" and #src.Status > 0) and src.Status or nil
    elseif key == "HeroKilled" then
        return tonumber(src.HeroKilled or src.HerosKilled)
    elseif key == "VillainKilled" then
        return tonumber(src.VillainKilled or src.VillainsKilled)
    elseif key == "InnocentKilled" then
        return tonumber(src.InnocentKilled or src.InnocentsKilled)
    end
    return nil
end

function State.getStat(key)
    local live = State.getClientData()
    if key == "TP" then
        local liveTp = type(live) == "table" and tonumber(live.TotalPower) or nil
        if liveTp and liveTp > 0 then
            return liveTp
        end
        local mirTp = tonumber(mirroredData.TotalPower)
        if mirTp and mirTp > 0 then
            return mirTp
        end
        return State.getStat("FS") + State.getStat("BT") + State.getStat("PP") + State.getStat("MS") + State.getStat("JF")
    elseif key == "Rank" then
        return State.getRankName()
    end

    local v = extractFromSource(live, key)
    if v ~= nil then
        return v
    end
    v = extractFromSource(mirroredData, key)
    if v ~= nil then
        return v
    end

    if key == "Reputation" then
        local okAttr, attr = pcall(function()
            return LocalPlayer and LocalPlayer:GetAttribute("Reputation")
        end)
        if okAttr and tonumber(attr) ~= nil then
            return tonumber(attr)
        end
    elseif key == "Status" then
        local ls = LocalPlayer and LocalPlayer:FindFirstChild("leaderstats")
        local st = ls and ls:FindFirstChild("Status")
        if st and tostring(st.Value) ~= "" then
            return tostring(st.Value)
        end
    end

    local fb = readGuiFallback()
    if key == "Status" then
        return (type(fb.Status) == "string" and #fb.Status > 0) and fb.Status or "Innocent"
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

function State.acquireActionLock(owner, ttlSec)
    local key = tostring(owner or "")
    if #key == 0 then
        return false
    end
    local now = os.clock()
    if actionLockState.owner ~= nil and actionLockState.owner ~= key and now < actionLockState.expiresAt then
        return false
    end
    actionLockState.owner = key
    actionLockState.expiresAt = now + math.max(0.1, tonumber(ttlSec) or 5.0)
    return true
end

function State.releaseActionLock(owner)
    if type(owner) ~= "string" or #owner == 0 then
        return false
    end
    if actionLockState.owner == owner then
        actionLockState.owner = nil
        actionLockState.expiresAt = 0
        return true
    end
    return false
end

function State.getActionLockOwner()
    local now = os.clock()
    if actionLockState.owner ~= nil and now < actionLockState.expiresAt then
        return actionLockState.owner
    end
    return nil
end

function State.renewActionLock(ttlSec, expectedOwner)
    local now = os.clock()
    if actionLockState.owner ~= nil and actionLockState.expiresAt > now then
        if expectedOwner ~= nil and actionLockState.owner ~= expectedOwner then
            return false
        end
        actionLockState.expiresAt = math.max(actionLockState.expiresAt, now + math.max(0.1, tonumber(ttlSec) or 5.0))
        return true
    end
    return false
end

function State.isActionLockedByOther(owner)
    local key = tostring(owner or "")
    local now = os.clock()
    if actionLockState.owner == nil then
        return false
    end
    if now >= actionLockState.expiresAt then
        actionLockState.owner = nil
        actionLockState.expiresAt = 0
        return false
    end
    return actionLockState.owner ~= key
end

function State.fireRemote(payload, opts)
    local remote = State.getRemote()
    if not remote then
        return false, "RemoteEvent not found"
    end
    local now = os.clock()
    local cutoff = now - remoteRateState.windowSec
    local timestamps = remoteRateState.timestamps
    local writeIdx = 1
    for readIdx = 1, #timestamps do
        local ts = timestamps[readIdx]
        if ts >= cutoff then
            timestamps[writeIdx] = ts
            writeIdx = writeIdx + 1
        end
    end
    for i = writeIdx, #timestamps do
        timestamps[i] = nil
    end
    local remoteTag = type(payload) == "table" and payload[1] or nil
    local isPriority = (type(opts) == "table" and opts.priority == true)
        or (remoteTag ~= nil and remoteRateState.priority[remoteTag] == true)
    if (not isPriority) and #timestamps >= remoteRateState.maxPerSec then
        return false, "rate_limited"
    end
    if isPriority and #timestamps >= (remoteRateState.maxPriorityPerSec or 36) then
        return false, "priority_rate_limited"
    end
    local ok, err = pcall(function()
        remote:FireServer(payload)
    end)
    if ok then
        State.remoteCount = State.remoteCount + 1
        table.insert(timestamps, now)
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

function State.recordHop()
    State.hopCount = (tonumber(State.hopCount) or 0) + 1
    return State.hopCount
end

function State.setActiveTrainStats(primaryStat, dualStat, ...)
    local extraCount = select("#", ...)
    local reason, longTermStat = ...
    State.activeTrainStat = (type(primaryStat) == "string" and #primaryStat > 0) and primaryStat or nil
    State.activeTrainDualStat = (type(dualStat) == "string" and #dualStat > 0) and dualStat or nil
    if extraCount >= 1 then
        State.activeTrainReason = (type(reason) == "string" and #reason > 0) and reason or nil
    else
        State.activeTrainReason = nil
    end
    if extraCount >= 2 then
        State.longTermTrainStat = (type(longTermStat) == "string" and #longTermStat > 0) and longTermStat or nil
    elseif not State.activeTrainStat then
        State.longTermTrainStat = nil
    end
    if State.activeTrainStat then
        State.lastTrainStat = State.activeTrainStat
        State.lastTrainDualStat = State.activeTrainDualStat
        State.lastTrainReason = State.activeTrainReason
        if State.longTermTrainStat ~= nil then
            State.lastLongTermTrainStat = State.longTermTrainStat
        end
        State.lastTrainStatAt = os.clock()
    end
end

function State.getRecentTrainStats(graceSec)
    if State.activeTrainStat then
        return State.activeTrainStat, State.activeTrainDualStat, State.activeTrainReason, State.longTermTrainStat
    end
    if State.lastTrainStat and (os.clock() - (State.lastTrainStatAt or 0)) <= (tonumber(graceSec) or 20) then
        return State.lastTrainStat, State.lastTrainDualStat, State.lastTrainReason, State.lastLongTermTrainStat
    end
    return nil, nil, nil, nil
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

function State.recordTravelMetric(kind, distStuds)
    local d = math.max(0, tonumber(distStuds) or 0)
    if kind == "native_tp" then
        antiBanStats.nativeTpCount = antiBanStats.nativeTpCount + 1
    elseif kind == "fly_glide" then
        antiBanStats.flyGlideCount = antiBanStats.flyGlideCount + 1
    elseif kind == "raw_cframe" then
        if d < 45 then
            return
        end
        antiBanStats.rawCframeCount = antiBanStats.rawCframeCount + 1
        antiBanStats.lastRawCframeAt = os.clock()
        if d > antiBanStats.maxRawCframeStuds then
            antiBanStats.maxRawCframeStuds = d
        end
    elseif kind == "emergency_cframe" then
        antiBanStats.emergencyCframeCount = antiBanStats.emergencyCframeCount + 1
        antiBanStats.lastRawCframeAt = os.clock()
        if d > antiBanStats.maxEmergencyStuds then
            antiBanStats.maxEmergencyStuds = d
        end
    end
end

function State.recordSleighCruise()
    antiBanStats.sleighCruiseCount = (antiBanStats.sleighCruiseCount or 0) + 1
end

function State.recordPunchReachBlocked()
    antiBanStats.punchReachBlockedCount = antiBanStats.punchReachBlockedCount + 1
end

function State.getAntiBanTelemetry()
    local ghostTotal = antiBanStats.nativeTpCount + antiBanStats.flyGlideCount + (antiBanStats.sleighCruiseCount or 0)
    local rawTotal = antiBanStats.rawCframeCount
    local denom = ghostTotal + rawTotal
    local ghostRatioPct = denom > 0 and (math.floor((ghostTotal / denom) * 1000 + 0.5) / 10) or 100.0
    local maxRaw = math.floor(antiBanStats.maxRawCframeStuds * 10 + 0.5) / 10
    local maxEmergency = math.floor(antiBanStats.maxEmergencyStuds * 10 + 0.5) / 10
    local watchlistRisk = "SAFE"
    if rawTotal >= 5 and (ghostRatioPct < 50 or maxRaw > 1000) then
        watchlistRisk = "ELEVATED"
    elseif rawTotal > 0 and (ghostRatioPct < 85 or maxRaw > 600) then
        watchlistRisk = "LOW"
    end
    return {
        nativeTpCount = antiBanStats.nativeTpCount,
        flyGlideCount = antiBanStats.flyGlideCount,
        sleighCruiseCount = antiBanStats.sleighCruiseCount or 0,
        rawCframeCount = antiBanStats.rawCframeCount,
        emergencyCframeCount = antiBanStats.emergencyCframeCount,
        punchReachBlockedCount = antiBanStats.punchReachBlockedCount,
        maxRawCframeStuds = maxRaw,
        maxEmergencyStuds = maxEmergency,
        lastRawCframeAt = antiBanStats.lastRawCframeAt,
        ghostRatioPct = ghostRatioPct,
        watchlistRisk = watchlistRisk,
    }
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

function State.resetRollingSamples()
    rollingSamples = {}
    lastRollingSampleAt = 0
    steadyTokenEvents = {}
    lastSteadyTokenVal = nil
    steadyTokenWindowStartAt = 0
end

function State.sampleRollingStats(force)
    local now = os.clock()
    local curTokens = tonumber(State.getStat("Tokens")) or 0
    if lastSteadyTokenVal == nil then
        lastSteadyTokenVal = curTokens
        steadyTokenWindowStartAt = now
    else
        local dTok = curTokens - lastSteadyTokenVal
        lastSteadyTokenVal = curTokens
        local burstCap = State.getSteadyTokenBurstCap()
        if dTok > 0 and dTok <= burstCap then
            table.insert(steadyTokenEvents, { t = now, d = dTok })
        end
    end
    local tokCutoff = now - STEADY_TOKEN_WINDOW_SEC
    while #steadyTokenEvents > 0 and steadyTokenEvents[1].t < tokCutoff do
        table.remove(steadyTokenEvents, 1)
    end
    if (not force) and (now - lastRollingSampleAt) < 1.5 then
        return
    end
    lastRollingSampleAt = now
    local cutoff = now - ROLLING_WINDOW_SEC
    for _, statCode in ipairs({ "FS", "BT", "PP", "MS", "JF", "Shards", "Kills" }) do
        local list = rollingSamples[statCode]
        if not list then
            list = {}
            rollingSamples[statCode] = list
        end
        local val = (statCode == "Kills") and (tonumber(State.mobKills) or 0) or (tonumber(State.getStat(statCode)) or 0)
        table.insert(list, { t = now, v = val })
        while #list > 2 and list[1].t < cutoff do
            table.remove(list, 1)
        end
        while #list > 45 do
            table.remove(list, 1)
        end
    end
end

function State.getRollingRatePerSec(statCode, strictRolling)
    State.sampleRollingStats(false)
    local list = rollingSamples[statCode]
    if type(list) == "table" and #list >= 2 then
        local first = list[1]
        local last = list[#list]
        local dt = last.t - first.t
        local dv = last.v - first.v
        if dt >= ROLLING_MIN_SPAN_SEC then
            if dv > 0 then
                local rate = dv / dt
                if rate == rate and rate ~= math.huge and rate ~= -math.huge and rate > 0 then
                    return rate
                end
            elseif strictRolling == true then
                return 0
            end
        end
    end
    if strictRolling == true then
        return 0
    end
    local sessionRates = State.getSessionRates()
    local perHour = tonumber(sessionRates and sessionRates[statCode]) or 0
    if perHour > 0 and perHour == perHour and perHour ~= math.huge then
        return perHour / 3600
    end
    return 0
end

function State.getSteadyTokenBurstCap()
    local rankTokMin = tonumber(readRankTokenPerMinDirect()) or 0
    return math.max(STEADY_TOKEN_BURST_CAP, math.floor(rankTokMin * 2.5))
end

function State.getSteadyTokenRatePerSec()
    local rankTokMin = tonumber(readRankTokenPerMinDirect()) or 0
    local rankBaseline = math.max(0, rankTokMin / 60)
    if #steadyTokenEvents == 0 or steadyTokenWindowStartAt <= 0 then
        return rankBaseline
    end
    local now = os.clock()
    local tokCutoff = now - STEADY_TOKEN_WINDOW_SEC
    while #steadyTokenEvents > 0 and steadyTokenEvents[1].t < tokCutoff do
        table.remove(steadyTokenEvents, 1)
    end
    if #steadyTokenEvents == 0 then
        return rankBaseline
    end
    local windowSpan = now - steadyTokenWindowStartAt
    if windowSpan < 60 then
        return rankBaseline
    end
    local burstCap = State.getSteadyTokenBurstCap()
    local sum = 0
    for _, ev in ipairs(steadyTokenEvents) do
        local d = tonumber(ev.d) or 0
        if d > 0 and d <= burstCap then
            sum = sum + d
        end
    end
    local span = math.min(STEADY_TOKEN_WINDOW_SEC, math.max(60, windowSpan))
    local steadyRate = sum / span
    if steadyRate ~= steadyRate or steadyRate == math.huge or steadyRate <= 0 then
        return rankBaseline
    end
    return steadyRate
end

function State.getTimeCoinInfo()
    local perCoin = math.max(1, tonumber(timeCoinState.perCoin) or 3600)
    local coins = math.max(0, tonumber(timeCoinState.coins) or 0)
    local seconds = math.max(0, tonumber(timeCoinState.seconds) or 0)
    local coinsPerHour = math.max(1, math.floor(3600 / perCoin + 0.5))
    local nextCoinMin = 0
    if timeCoinState.loaded == true then
        local elapsed = math.max(0, os.clock() - (timeCoinState.updatedAt or os.clock()))
        local remSec = perCoin - seconds
        if elapsed > 0 and perCoin > 0 then
            local totalSec = seconds + elapsed
            local extraCoins = math.floor(totalSec / perCoin)
            if extraCoins > 0 then
                coins = coins + extraCoins
            end
            remSec = perCoin - (totalSec % perCoin)
        end
        nextCoinMin = math.clamp(math.ceil(remSec / 60), 1, math.max(60, math.ceil(perCoin / 60)))
    end
    local passesCopy = {}
    local nextAffordablePass = nil
    local x2SkillEntry = nil
    local rawPasses = type(timeCoinState.passes) == "table" and timeCoinState.passes or {}
    for k, v in pairs(rawPasses) do
        local keyStr = tostring(k)
        if type(v) == "table" then
            local pPrice = tonumber(v.Price or v.Cost or v.Coins) or 0
            local pOwned = (v.Owned == true) or (v.Bought == true) or (v.Unlocked == true)
            local pAff = (not pOwned) and pPrice > 0 and coins >= pPrice
            local norm = {
                id = keyStr,
                name = tostring(v.Name or v.Label or keyStr),
                price = pPrice,
                owned = pOwned,
                affordable = pAff,
                shortfall = pOwned and 0 or math.max(0, pPrice - coins),
            }
            passesCopy[keyStr] = norm
            if pAff and (not nextAffordablePass or pPrice < nextAffordablePass.price) then
                nextAffordablePass = norm
            end
            if string.lower(keyStr) == "x2skillspeed" then
                x2SkillEntry = norm
            end
        elseif type(v) == "boolean" then
            passesCopy[keyStr] = { id = keyStr, name = keyStr, price = 0, owned = v, affordable = false, shortfall = 0 }
            if string.lower(keyStr) == "x2skillspeed" then
                x2SkillEntry = passesCopy[keyStr]
            end
        elseif type(v) == "number" then
            local pAff = v > 0 and coins >= v
            local norm = { id = keyStr, name = keyStr, price = v, owned = false, affordable = pAff, shortfall = math.max(0, v - coins) }
            passesCopy[keyStr] = norm
            if pAff and (not nextAffordablePass or v < nextAffordablePass.price) then
                nextAffordablePass = norm
            end
            if string.lower(keyStr) == "x2skillspeed" then
                x2SkillEntry = norm
            end
        end
    end
    local x2Owned = State.hasFastSkillSpeed() or (x2SkillEntry ~= nil and x2SkillEntry.owned == true)
    local x2Price = x2SkillEntry and x2SkillEntry.price or 0
    local x2Info = {
        owned = x2Owned,
        price = x2Price,
        affordable = (not x2Owned) and x2Price > 0 and coins >= x2Price,
        shortfall = x2Owned and 0 or math.max(0, x2Price - coins),
    }
    return {
        loaded = timeCoinState.loaded == true,
        coins = coins,
        perCoin = perCoin,
        coinsPerHour = coinsPerHour,
        nextCoinMin = nextCoinMin,
        passes = passesCopy,
        x2SkillSpeed = x2Info,
        nextAffordablePass = nextAffordablePass,
    }
end

function State.getTimeCoinShopSnapshot()
    local perCoin = math.max(1, tonumber(timeCoinState.perCoin) or 3600)
    local coins = math.max(0, tonumber(timeCoinState.coins) or 0)
    local seconds = tonumber(timeCoinState.seconds) or 0
    local coinsPerHour = math.max(1, math.floor(3600 / perCoin + 0.5))
    local function copyMapOrArray(src)
        local out = {}
        if type(src) == "table" then
            for k, v in pairs(src) do
                if type(v) == "table" then
                    local inner = {}
                    for ik, iv in pairs(v) do
                        inner[ik] = iv
                    end
                    out[k] = inner
                else
                    out[k] = v
                end
            end
        end
        return out
    end
    return {
        coins = coins,
        perCoin = perCoin,
        seconds = seconds,
        coinsPerHour = coinsPerHour,
        loaded = timeCoinState.loaded == true,
        passes = copyMapOrArray(timeCoinState.passes),
        rows = copyMapOrArray(timeCoinState.rows),
        sells = copyMapOrArray(timeCoinState.sells),
        offers = copyMapOrArray(timeCoinState.offers),
        lastOfferAt = tonumber(timeCoinState.lastOfferAt) or 0,
    }
end

function State.getTimeCoinOfferSummary()
    local info = State.getTimeCoinInfo()
    local coins = math.max(0, tonumber(timeCoinState.coins) or 0)
    local perCoin = math.max(1, tonumber(timeCoinState.perCoin) or 3600)
    local coinsPerHour = math.max(1, math.floor(3600 / perCoin + 0.5))
    local x2Owned = (type(info) == "table" and type(info.x2SkillSpeed) == "table" and info.x2SkillSpeed.owned == true) or State.hasFastSkillSpeed()
    local x2Price = (type(info) == "table" and type(info.x2SkillSpeed) == "table" and (tonumber(info.x2SkillSpeed.price) or 0) > 0) and tonumber(info.x2SkillSpeed.price) or 799
    local x2Shortfall = x2Owned and 0 or math.max(0, x2Price - coins)
    local activeOffers = {}
    local seenIds = {}
    local function pushOffer(id, entry)
        local key = tostring(id or "")
        if #key == 0 or seenIds[key] then
            return
        end
        local price = 0
        local name = key
        if type(entry) == "table" then
            price = tonumber(entry.Price or entry.price or entry.Cost or entry.cost) or 0
            name = tostring(entry.Name or entry.name or entry.Title or entry.title or entry.Label or key)
        elseif type(entry) == "number" then
            price = entry
        end
        seenIds[key] = true
        table.insert(activeOffers, {
            id = key,
            name = name,
            price = price,
            affordable = price > 0 and coins >= price,
        })
    end
    if type(timeCoinState.offers) == "table" then
        if tonumber(timeCoinState.offers.Price) or tonumber(timeCoinState.offers.price) then
            pushOffer(timeCoinState.offers.Id or timeCoinState.offers.id or timeCoinState.offers.Name or "active_offer", timeCoinState.offers)
        else
            for k, v in pairs(timeCoinState.offers) do
                pushOffer(k, v)
            end
        end
    end
    if type(timeCoinState.rows) == "table" then
        for k, v in pairs(timeCoinState.rows) do
            if type(v) == "table" and (tonumber(v.Price or v.price) or 0) > 0 then
                pushOffer(k, v)
            end
        end
    end
    if type(timeCoinState.sells) == "table" then
        for idx, s in ipairs(timeCoinState.sells) do
            if type(s) == "string" and #s > 0 and not seenIds[s] then
                pushOffer("sell_" .. tostring(idx), { Name = s, Price = 0 })
            end
        end
    end
    table.sort(activeOffers, function(a, b)
        if a.affordable ~= b.affordable then
            return a.affordable
        end
        if a.price ~= b.price then
            return a.price < b.price
        end
        return a.id < b.id
    end)
    return {
        loaded = timeCoinState.loaded == true,
        coins = coins,
        coinsPerHour = coinsPerHour,
        x2Owned = x2Owned,
        x2Shortfall = x2Shortfall,
        activeOffers = activeOffers,
    }
end

function State.captureBaseline()
    State.startedAt = os.clock()
    State.baseline = State.getAllStats()
    State.resetRollingSamples()
end

function State.getSessionGains()
    local nowStats = State.getAllStats()
    if not State.baseline or ((tonumber(State.baseline.TP) or 0) == 0 and (tonumber(nowStats.TP) or 0) > 0) then
        State.baseline = nowStats
        State.startedAt = os.clock()
    end
    local elapsedSec = math.max(1, os.clock() - State.startedAt)
    local function gain(k)
        local diff = (tonumber(nowStats[k]) or 0) - (tonumber(State.baseline[k]) or 0)
        if diff < 0 or diff ~= diff or diff == math.huge or diff == -math.huge then
            return 0
        end
        return diff
    end
    return {
        elapsedSec = elapsedSec,
        FS = gain("FS"),
        BT = gain("BT"),
        PP = gain("PP"),
        MS = gain("MS"),
        JF = gain("JF"),
        TP = gain("TP"),
        Tokens = gain("Tokens"),
        Shards = gain("Shards"),
        Kills = math.max(0, tonumber(State.mobKills) or 0),
    }
end

function State.getSessionRates()
    local gains = State.getSessionGains()
    local hours = gains.elapsedSec / 3600
    return {
        elapsedSec = gains.elapsedSec,
        FS = gains.FS / hours,
        BT = gains.BT / hours,
        PP = gains.PP / hours,
        MS = gains.MS / hours,
        JF = gains.JF / hours,
        Tokens = gains.Tokens / hours,
        Shards = gains.Shards / hours,
        Kills = gains.Kills / hours,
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
    if friendCache[uid] == true then
        return true
    end
    if powerIntelCache.friendsAsyncLoaded == true then
        return false
    end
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
    State.isKillingIntentActive = false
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
            State.isKillingIntentActive = false
        else
            State.isDead = false
    State.isKillingIntentActive = false
        end
        activeDiedConn = hum.Died:Connect(function()
            State.isDead = true
            State.isKillingIntentActive = false
        end)
    end)
end

-- --- Read-Only Remote Mirror ---
local function shallowCopyTable(tbl)
    local out = {}
    if type(tbl) == "table" then
        for k, v in pairs(tbl) do
            out[k] = v
        end
    end
    return out
end

local GAIN_MIRROR_KEYS = {
    FS_Gained_Handler = "FistStrength",
    BT_Gained_Handler = "BodyToughness",
    MS_Gained_Handler = "MovementSpeed",
    JF_Gained_Handler = "JumpForce",
    PP_Gained_Handler = "PsychicPower",
    UpdateToken_Handler = "Token",
}

local function onMirroredClientEvent(...)
    local args = { ... }
    if type(args[1]) == "table" then
        args = args[1]
    end
    local ev = args[1]
    if type(ev) ~= "string" then
        return
    end
    if ev == "SetUpGuiInfo" then
        if type(args[2]) == "table" and args[2].Settings ~= nil then
            mirroredData.Settings = args[2].Settings
        end
        if type(args[3]) == "table" then
            for k, v in pairs(args[3]) do
                mirroredData[k] = v
            end
            mirroredData.Finished_SetUpGuiInfo = true
        end
    elseif ev == "UpdateBasicStats" and type(args[2]) == "table" then
        for k, v in pairs(args[2]) do
            mirroredData[k] = v
        end
    elseif GAIN_MIRROR_KEYS[ev] and args[2] ~= nil then
        mirroredData[GAIN_MIRROR_KEYS[ev]] = args[2]
    elseif ev == "GiveTokenNoti" and args[3] ~= nil then
        mirroredData.Token = args[3]
    elseif ev == "Inv_Handler" then
        local action = args[2]
        local payload = args[3]
        local extra = args[4]
        if action == "Full" and type(payload) == "table" then
            if payload.Equipment ~= nil then
                mirroredData.Equipment = payload.Equipment
            end
            if payload.Items ~= nil then
                mirroredData.Items = payload.Items
            end
            if type(payload.Skins) == "table" then
                mirroredSkins = shallowCopyTable(payload.Skins)
            end
        elseif action == "EquipmentUpdated" then
            if payload ~= nil then
                mirroredData.Equipment = payload
            end
            if type(extra) == "table" and type(extra.Skins) == "table" then
                mirroredSkins = shallowCopyTable(extra.Skins)
            end
        elseif (action == "ItemAdded" or action == "ItemUpdated") and type(payload) == "table" and payload.itemID ~= nil then
            if type(mirroredData.Items) ~= "table" then
                mirroredData.Items = {}
            end
            mirroredData.Items[payload.itemID] = payload.amount
        elseif action == "ItemRemoved" and type(payload) == "string" and type(mirroredData.Items) == "table" then
            mirroredData.Items[payload] = nil
        end
    elseif ev == "RankTokens_Handler" then
        local rates = args[2]
        local eventMulti = tonumber(args[3]) or 1
        local repTier = tonumber(args[4]) or 0
        local repBonusPerTier = tonumber(args[5]) or 0
        local baseMax = 0
        local copiedRates = {}
        if type(rates) == "table" then
            for k, v in pairs(rates) do
                local nv = tonumber(v) or 0
                copiedRates[k] = nv
                if nv > baseMax then
                    baseMax = nv
                end
            end
        end
        local multRep = (repTier > 0) and (1 + repTier * repBonusPerTier) or 1
        v138State.rankTokens.rates = copiedRates
        v138State.rankTokens.eventMulti = eventMulti
        v138State.rankTokens.repTier = repTier
        v138State.rankTokens.repBonusPerTier = repBonusPerTier
        v138State.rankTokens.effectivePerMin = baseMax * eventMulti * multRep
        v138State.rankTokens.loaded = baseMax > 0
    elseif ev == "TokenGift_Handler" then
        local action = args[2]
        local amount = tonumber(args[3]) or 0
        if action == "Offer" and amount > 0 then
            v138State.tokenGift.pendingAmount = amount
            v138State.tokenGift.kind = (type(args[4]) == "string" and #args[4] > 0) and args[4] or nil
            v138State.tokenGift.breakdown = type(args[5]) == "table" and args[5] or nil
            v138State.tokenGift.claimed = false
            v138State.tokenGift.lastOfferAt = os.clock()
        elseif action == "Claimed" then
            v138State.tokenGift.pendingAmount = 0
            v138State.tokenGift.claimed = true
            v138State.tokenGift.lastClaimedAt = os.clock()
            v138State.tokenGift.kind = nil
            v138State.tokenGift.breakdown = nil
        end
    elseif ev == "GuardianState_Handler" then
        local g = v138State.guardian
        g.unlocked = args[2] == true
        g.mission1Pts = tonumber(args[3]) or 0
        g.mission1Goal = math.max(1, tonumber(args[4]) or 500)
        g.guardingName = (type(args[5]) == "string" and #args[5] > 0) and args[5] or nil
        g.guardedByName = (type(args[6]) == "string" and #args[6] > 0) and args[6] or nil
        local m2 = args[9]
        if type(m2) == "table" then
            g.mission2Min = tonumber(m2.Minutes) or 0
            g.mission2Goal = math.max(1, tonumber(m2.Goal) or 300)
            g.powerSenseUnlocked = m2.Has == true
        end
        local guardedByRaw = args[10]
        local guardedByList = {}
        if type(guardedByRaw) == "table" then
            for _, item in ipairs(guardedByRaw) do
                if type(item) == "string" and #item > 0 then
                    table.insert(guardedByList, item)
                elseif typeof(item) == "Instance" and item:IsA("Player") then
                    table.insert(guardedByList, item.Name)
                elseif type(item) == "table" and type(item.Name) == "string" and #item.Name > 0 then
                    table.insert(guardedByList, item.Name)
                end
            end
        end
        g.guardedByList = guardedByList
    elseif ev == "GuardianLink" then
        local function resolvePlayerRef(ref)
            if typeof(ref) == "Instance" and ref:IsA("Player") then
                return ref
            elseif type(ref) == "number" then
                local okP, plrObj = pcall(Players.GetPlayerByUserId, Players, ref)
                return okP and plrObj or nil
            elseif type(ref) == "string" and #ref > 0 then
                return Players:FindFirstChild(ref)
            end
            return nil
        end
        local links = v138State.guardian.activeLinks
        local guardPlr = resolvePlayerRef(args[2])
        local protectedRef = args[3]
        if protectedRef == nil or protectedRef == false or protectedRef == "" then
            if guardPlr then
                links[guardPlr.UserId] = nil
                for uid, entry in pairs(links) do
                    if entry and entry.guardian == guardPlr then
                        links[uid] = nil
                    end
                end
            end
        else
            local protectedPlr = resolvePlayerRef(protectedRef)
            if guardPlr and protectedPlr and guardPlr ~= protectedPlr then
                links[protectedPlr.UserId] = {
                    guardian = guardPlr,
                    guarded = protectedPlr,
                    seenAt = os.clock(),
                }
            elseif protectedPlr then
                links[protectedPlr.UserId] = nil
            end
        end
    elseif ev == "GuardianHit" then
        local function resolvePlayerRef(ref)
            if typeof(ref) == "Instance" and ref:IsA("Player") then
                return ref
            elseif type(ref) == "number" then
                local okP, plrObj = pcall(Players.GetPlayerByUserId, Players, ref)
                return okP and plrObj or nil
            elseif type(ref) == "string" and #ref > 0 then
                return Players:FindFirstChild(ref)
            end
            return nil
        end
        local g = v138State.guardian
        if args[3] == nil or args[3] == false or args[3] == "" then
            g.lastHitAt = os.clock()
            g.lastHitPlayer = resolvePlayerRef(args[2])
        else
            local links = g.activeLinks
            local guardPlr = resolvePlayerRef(args[2])
            local protectedPlr = resolvePlayerRef(args[3])
            if protectedPlr and protectedPlr.UserId ~= nil then
                links[protectedPlr.UserId] = nil
            end
            if guardPlr and protectedPlr then
                for uid, entry in pairs(links) do
                    if entry and entry.guardian == guardPlr and (entry.guarded == protectedPlr or uid == protectedPlr.UserId) then
                        links[uid] = nil
                    end
                end
            end
            g.lastShatterAt = os.clock()
            g.lastShatterGuardian = guardPlr
            g.lastShatterGuarded = protectedPlr
            if type(g.onShatter) == "function" then
                pcall(g.onShatter, guardPlr, protectedPlr)
            end
        end
    elseif ev == "PowerSense_Handler" then
        local ps = v138State.powerSense
        ps.active = args[2] == true
        local rebuilt = setmetatable({}, { __mode = "k" })
        if ps.active and type(args[3]) == "table" then
            for _, entry in ipairs(args[3]) do
                if type(entry) == "table" then
                    local plr = entry[1] or entry.player or entry.Player
                    local alpha = tonumber(entry[2] or entry.alpha or entry.Alpha) or 0
                    if typeof(plr) == "Instance" and plr:IsA("Player") and alpha > 0 then
                        rebuilt[plr] = {
                            alpha = math.clamp(alpha, 0, 1),
                            isWeaker = true,
                            updatedAt = os.clock(),
                            source = "power_sense",
                        }
                    end
                end
            end
        end
        ps.targets = rebuilt
    elseif ev == "BoardPage" then
        local boardKey = string.upper(tostring(args[2] or ""))
        local rows = args[4]
        local cacheField, countKey = nil, nil
        if boardKey == "TP" or boardKey == "TOTALPOWER" then
            cacheField, countKey = "lbMap", "tp"
        elseif boardKey == "FS" or boardKey == "FISTSTRENGTH" then
            cacheField, countKey = "fsMap", "fs"
        elseif boardKey == "BT" or boardKey == "BODYTOUGHNESS" then
            cacheField, countKey = "btMap", "bt"
        elseif boardKey == "PP" or boardKey == "PSYCHICPOWER" then
            cacheField, countKey = "ppMap", "pp"
        end
        if cacheField and countKey and type(rows) == "table" then
            if type(powerIntelCache[cacheField]) ~= "table" then
                powerIntelCache[cacheField] = {}
            end
            if type(powerIntelCache.deepMaps) ~= "table" then
                powerIntelCache.deepMaps = { tp = {}, fs = {}, bt = {}, pp = {} }
            end
            if type(powerIntelCache.deepMaps[countKey]) ~= "table" then
                powerIntelCache.deepMaps[countKey] = {}
            end
            local targetMap = powerIntelCache[cacheField]
            local deepMap = powerIntelCache.deepMaps[countKey]
            local addedCount = 0
            for _, row in ipairs(rows) do
                if type(row) == "table" then
                    local rawName = row.name or row.Name or row.PlayerName or row.UserName or row[1]
                    local rawNum = tonumber(row.rawNum or row.NumRaw or row.Value or row.Score or row[2])
                    if rawNum == nil then
                        local strVal = row.Score or row.Value or row[2]
                        if type(strVal) == "string" then
                            rawNum = State.parseShorthand(strVal)
                        end
                    end
                    local cleanName = normalizeLeaderboardName(rawName)
                    if #cleanName > 0 and rawNum and rawNum > 0 and rawNum == rawNum and rawNum ~= math.huge then
                        deepMap[cleanName] = rawNum
                        if targetMap[cleanName] == nil then
                            targetMap[cleanName] = rawNum
                            addedCount = addedCount + 1
                        end
                    end
                end
            end
            if addedCount > 0 then
                if type(powerIntelCache.boardCounts) ~= "table" then
                    powerIntelCache.boardCounts = { tp = 0, fs = 0, bt = 0, pp = 0 }
                end
                powerIntelCache.boardCounts[countKey] = (tonumber(powerIntelCache.boardCounts[countKey]) or 0) + addedCount
                if countKey == "tp" then
                    powerIntelCache.lbCount = powerIntelCache.boardCounts.tp
                end
            end
        end
    elseif ev == "Warning_EnemyTooStrong_Handler" or ev == "SkillResistance_Handler" then
        v138State.lastResistanceAt = os.clock()
        v138State.lastResistanceEvent = ev
        if type(v138State.resistanceHandler) == "function" then
            pcall(v138State.resistanceHandler, ev, args[2])
        end
    end
end

local function onTimeCoinClientEvent(ev, payload)
    local function copyNested(tbl)
        local copied = {}
        for k, v in pairs(tbl) do
            if type(v) == "table" then
                copied[k] = shallowCopyTable(v)
            else
                copied[k] = v
            end
        end
        return copied
    end
    if ev == "State" and type(payload) == "table" then
        timeCoinState.coins = tonumber(payload.Coins) or timeCoinState.coins
        timeCoinState.perCoin = math.max(1, tonumber(payload.PerCoin) or timeCoinState.perCoin or 3600)
        timeCoinState.seconds = tonumber(payload.Seconds) or 0
        if type(payload.Passes) == "table" then
            timeCoinState.passes = copyNested(payload.Passes)
        end
        if type(payload.Rows) == "table" then
            timeCoinState.rows = copyNested(payload.Rows)
        end
        if type(payload.Sells) == "table" then
            timeCoinState.sells = copyNested(payload.Sells)
        end
        if type(payload.Offers) == "table" then
            timeCoinState.offers = copyNested(payload.Offers)
        elseif type(payload.Offer) == "table" then
            timeCoinState.offers = copyNested(payload.Offer)
        end
        timeCoinState.updatedAt = os.clock()
        timeCoinState.loaded = true
    elseif ev == "Offer" and type(payload) == "table" then
        if type(payload.Offers) == "table" then
            timeCoinState.offers = copyNested(payload.Offers)
        elseif type(payload.Offer) == "table" then
            timeCoinState.offers = copyNested(payload.Offer)
        else
            timeCoinState.offers = copyNested(payload)
        end
        timeCoinState.lastOfferAt = os.clock()
        timeCoinState.updatedAt = os.clock()
        timeCoinState.loaded = true
    elseif ev == "Result" and type(payload) == "table" and payload.Result == "Done" then
        if payload.Coins ~= nil then
            timeCoinState.coins = tonumber(payload.Coins) or timeCoinState.coins
        end
        if type(payload.Passes) == "table" then
            timeCoinState.passes = copyNested(payload.Passes)
        end
        if type(payload.Rows) == "table" then
            timeCoinState.rows = copyNested(payload.Rows)
        end
        if type(payload.Sells) == "table" then
            timeCoinState.sells = copyNested(payload.Sells)
        end
        if type(payload.Offers) == "table" then
            timeCoinState.offers = copyNested(payload.Offers)
        elseif type(payload.Offer) == "table" then
            timeCoinState.offers = copyNested(payload.Offer)
        end
        timeCoinState.updatedAt = os.clock()
        timeCoinState.loaded = true
    end
end

-- --- Delta Key-Lock State ---
local function ensureDiagnosticsDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(function()
        if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
            makefolder("GenesisHub")
        end
        if type(isfolder) ~= "function" or not isfolder("GenesisHub/diagnostics") then
            makefolder("GenesisHub/diagnostics")
        end
    end)
end

local function loadDeltaKeyState(forceReload)
    local nowClock = os.clock()
    if not forceReload and deltaKeyState.loaded and (nowClock - deltaKeyState.lastReloadAt) < 15.0 then
        return
    end
    deltaKeyState.loaded = true
    deltaKeyState.lastReloadAt = nowClock
    local foundValid = false
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, DELTA_KEY_STATE_PATH)
            if not okEx or not exists then
                return
            end
            local okRd, raw = pcall(readfile, DELTA_KEY_STATE_PATH)
            if not okRd or type(raw) ~= "string" or #raw == 0 then
                return
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if not okDec or type(decoded) ~= "table" then
                return
            end
            local dur = tonumber(decoded.durationSec) or DELTA_KEY_DEFAULT_DURATION_SEC
            if dur <= 0 then
                dur = DELTA_KEY_DEFAULT_DURATION_SEC
            end
            local ren = tonumber(decoded.renewedAt) or 0
            local exp = tonumber(decoded.expiresAt) or 0
            if exp <= 0 and ren > 0 then
                exp = ren + dur
            end
            if exp > 0 then
                deltaKeyState.renewedAt = ren > 0 and ren or math.max(0, exp - dur)
                deltaKeyState.expiresAt = exp
                deltaKeyState.durationSec = dur
                deltaKeyState.source = tostring(decoded.source or "file")
                deltaKeyState.updatedAt = tonumber(decoded.updatedAt) or 0
                foundValid = true
            end
        end)
    end
    if not foundValid then
        deltaKeyState.renewedAt = 0
        deltaKeyState.expiresAt = 0
        deltaKeyState.durationSec = DELTA_KEY_DEFAULT_DURATION_SEC
        deltaKeyState.source = "untracked"
        deltaKeyState.updatedAt = 0
    end
end

function State.getDeltaKeyStatus(forceReload, enabledOverride, lockMinOverride)
    loadDeltaKeyState(forceReload == true)
    local enabled = enabledOverride
    local lockMin = lockMinOverride
    if enabled == nil or lockMin == nil then
        local okCfg, cfgMod = pcall(require, "config")
        if okCfg and type(cfgMod) == "table" and type(cfgMod.get) == "function" then
            if enabled == nil then
                local cfgEn = cfgMod.get("surv_delta_key_lock_enabled")
                enabled = (cfgEn == nil) and true or (cfgEn == true)
            end
            if lockMin == nil then
                lockMin = tonumber(cfgMod.get("surv_delta_key_lock_min")) or 30
            end
        end
    end
    if enabled == nil then
        enabled = true
    end
    if lockMin == nil then
        lockMin = 30
    end
    local tracked = (tonumber(deltaKeyState.expiresAt) or 0) > 0
    local nowSec = os.time()
    local remainingSec = tracked and (deltaKeyState.expiresAt - nowSec) or nil
    local lockBufferSec = math.clamp(tonumber(lockMin) or 30, 5, 360) * 60
    local locked = tracked and (enabled == true) and (remainingSec <= lockBufferSec)
    local keyState
    if not tracked then
        keyState = "UNTRACKED"
    elseif not enabled then
        keyState = "DISABLED"
    elseif remainingSec <= 0 then
        keyState = "EXPIRED_LOCKED"
    elseif locked then
        keyState = "LOCKED"
    elseif remainingSec <= (lockBufferSec * 2) then
        keyState = "WARNING"
    else
        keyState = "ARMED"
    end
    local shortText
    if not tracked then
        shortText = "Untracked"
    elseif remainingSec <= 0 then
        shortText = "EXPIRED (" .. State.formatDuration(math.abs(remainingSec)) .. " ago)"
    else
        shortText = State.formatDuration(remainingSec) .. " left"
    end
    return {
        tracked = tracked,
        enabled = enabled == true,
        locked = locked == true,
        state = keyState,
        remainingSec = remainingSec,
        lockBufferSec = lockBufferSec,
        renewedAt = deltaKeyState.renewedAt,
        expiresAt = deltaKeyState.expiresAt,
        durationSec = deltaKeyState.durationSec,
        source = deltaKeyState.source,
        updatedAt = deltaKeyState.updatedAt,
        shortText = shortText,
    }
end

function State.isDeltaKeyLocked()
    return State.getDeltaKeyStatus(false).locked == true
end

function State.resetDeltaKeyTimer(durationSec, source)
    local nowSec = os.time()
    local dur = math.clamp(tonumber(durationSec) or DELTA_KEY_DEFAULT_DURATION_SEC, 3600, 86400 * 7)
    local src = tostring(source or "manual_reset")
    local existingLicenseHash = nil
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, DELTA_KEY_STATE_PATH)
            if okEx and exists then
                local okRd, raw = pcall(readfile, DELTA_KEY_STATE_PATH)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" and type(decoded.licenseHash) == "string" and #decoded.licenseHash > 0 then
                        existingLicenseHash = decoded.licenseHash
                    end
                end
            end
        end)
    end
    deltaKeyState.loaded = true
    deltaKeyState.lastReloadAt = os.clock()
    deltaKeyState.renewedAt = nowSec
    deltaKeyState.expiresAt = nowSec + dur
    deltaKeyState.durationSec = dur
    deltaKeyState.source = src
    deltaKeyState.updatedAt = nowSec
    local payload = {
        version = 1,
        renewedAt = nowSec,
        expiresAt = nowSec + dur,
        durationSec = dur,
        source = src,
        updatedAt = nowSec,
    }
    if existingLicenseHash ~= nil then
        payload.licenseHash = existingLicenseHash
    end
    local wroteOk = false
    if type(writefile) == "function" then
        ensureDiagnosticsDir()
        local okEnc, json = pcall(function()
            return HttpService:JSONEncode(payload)
        end)
        if okEnc and type(json) == "string" then
            local okWr = pcall(writefile, DELTA_KEY_STATE_PATH, json)
            wroteOk = okWr == true
        end
    end
    return wroteOk or (type(writefile) ~= "function"), State.getDeltaKeyStatus(false)
end

function State.setDeltaKeyRemainingHours(hours)
    local clampedHours = math.clamp(tonumber(hours) or 24, 0.1, 168)
    local dur = math.floor(clampedHours * 3600 + 0.5)
    local nowSec = os.time()
    local existingLicenseHash = nil
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, DELTA_KEY_STATE_PATH)
            if okEx and exists then
                local okRd, raw = pcall(readfile, DELTA_KEY_STATE_PATH)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" and type(decoded.licenseHash) == "string" and #decoded.licenseHash > 0 then
                        existingLicenseHash = decoded.licenseHash
                    end
                end
            end
        end)
    end
    deltaKeyState.loaded = true
    deltaKeyState.lastReloadAt = os.clock()
    deltaKeyState.renewedAt = nowSec
    deltaKeyState.expiresAt = nowSec + dur
    deltaKeyState.durationSec = dur
    deltaKeyState.source = "manual_set_hours"
    deltaKeyState.updatedAt = nowSec
    local payload = {
        version = 1,
        renewedAt = nowSec,
        expiresAt = nowSec + dur,
        durationSec = dur,
        source = "manual_set_hours",
        updatedAt = nowSec,
    }
    if existingLicenseHash ~= nil then
        payload.licenseHash = existingLicenseHash
    end
    local wroteOk = false
    if type(writefile) == "function" then
        ensureDiagnosticsDir()
        local okEnc, json = pcall(function()
            return HttpService:JSONEncode(payload)
        end)
        if okEnc and type(json) == "string" then
            local okWr = pcall(writefile, DELTA_KEY_STATE_PATH, json)
            wroteOk = okWr == true
        end
    end
    return wroteOk or (type(writefile) ~= "function"), State.getDeltaKeyStatus(false)
end

-- --- Lifecycle ---
function State.init()
    initGen = initGen + 1
    local myInitGen = initGen
    State.running = true
    State.paused = false
    State.updateGuardPaused = false
    State.updateGuardInfo = nil
    State.activeTrainStat = nil
    State.activeTrainDualStat = nil
    State.activeTrainReason = nil
    State.longTermTrainStat = nil
    State.lastTrainStat = nil
    State.lastTrainDualStat = nil
    State.lastTrainReason = nil
    State.lastLongTermTrainStat = nil
    State.lastTrainStatAt = 0
    State.hopCount = 0
    State.isDead = false
    State.isKillingIntentActive = false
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
    State.questTalkTarget = nil
    State.isRollingPack = false
    State.isRepAmbushing = false
    State.lastLocalSkillCastAt = 0
    State.lastFarmAnchor = nil
    State.remoteCount = 0
    State.uiDodgeHopRequested = false
    State.uiDodgeHopReason = nil
    State.rejoinHookActive = false
    State.isProxDodgeActive = false
    State.isHopShieldActive = false
    State.uiHopHoldActive = false
    State.isUiOpen = false
    State.isRepQuestDetour = false
    State.isRepSafeZoneStaging = false
    State.isBtRetreating = false
    State.activeBtStepLabel = "None"
    State.lastSelfProjectileAt = 0
    State.mobKills = 0
    State.repKills = 0
    State.counterKills = 0
    State.deaths = 0
    State.griefDeaths = 0
    State.proxDodgeCount = 0
    State.uiDodgeCount = 0
    State.mobDodgeCount = 0
    antiBanStats = {
        nativeTpCount = 0,
        flyGlideCount = 0,
        sleighCruiseCount = 0,
        rawCframeCount = 0,
        emergencyCframeCount = 0,
        punchReachBlockedCount = 0,
        maxRawCframeStuds = 0,
        maxEmergencyStuds = 0,
        lastRawCframeAt = 0,
    }
    State.loadVisitedServers()
    deathTimestamps = {}
    remoteCooldowns = {}
    remoteRateState.timestamps = {}
    actionLockState.owner = nil
    actionLockState.expiresAt = 0
    friendPending = {}
    friendRetryAt = {}
    powerIntelCache.deepMaps = { tp = {}, fs = {}, bt = {}, pp = {} }
    powerIntelCache.friendsAsyncLoaded = false
    powerIntelCache.observedOffense = {}
    powerIntelCache.deepScan = {
        boardIdx = 1,
        page = 2,
        lastReqAt = 0,
        cooldownUntil = 0,
    }
    powerIntelCache.rankInfoFailedAt = 0
    mirroredData = {}
    mirroredSkins = {}
    State.resetRollingSamples()
    timeCoinState = {
        coins = 0,
        perCoin = 3600,
        seconds = 0,
        updatedAt = 0,
        loaded = false,
        passes = {},
        rows = {},
        sells = {},
        offers = {},
        lastOfferAt = 0,
    }
    v138State = createV138State()
    State.captureBaseline()

    local function bindMainRemote(rem)
        if rem and rem:IsA("RemoteEvent") then
            local okConn, rConn = pcall(function()
                return rem.OnClientEvent:Connect(onMirroredClientEvent)
            end)
            if okConn and rConn then
                table.insert(connections, rConn)
                return true
            end
        end
        return false
    end

    local function bindTimeCoinRemote(tcRem)
        if tcRem and tcRem:IsA("RemoteEvent") then
            local okTcConn, tcConn = pcall(function()
                return tcRem.OnClientEvent:Connect(onTimeCoinClientEvent)
            end)
            if okTcConn and tcConn then
                table.insert(connections, tcConn)
                task.defer(function()
                    pcall(function()
                        tcRem:FireServer("State")
                    end)
                end)
                return true
            end
        end
        return false
    end

    local mainBound = bindMainRemote(State.getRemote())
    local tcBound = bindTimeCoinRemote(ReplicatedStorage:FindFirstChild("TimeCoinRemote"))
    if (not mainBound) or (not tcBound) then
        task.spawn(function()
            for _ = 1, 20 do
                if not State.running or myInitGen ~= initGen then
                    return
                end
                task.wait(0.5)
                if not State.running or myInitGen ~= initGen then
                    return
                end
                if not mainBound then
                    mainBound = bindMainRemote(State.getRemote())
                end
                if not tcBound then
                    tcBound = bindTimeCoinRemote(ReplicatedStorage:FindFirstChild("TimeCoinRemote"))
                end
                if mainBound and tcBound then
                    return
                end
            end
        end)
    end

    local FRIENDS_CACHE_PATH = "GenesisHub/cache/friends.json"
    local localUid = LocalPlayer and LocalPlayer.UserId or 0
    if localUid > 0 and type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, FRIENDS_CACHE_PATH)
            if okEx and exists then
                local okRd, raw = pcall(readfile, FRIENDS_CACHE_PATH)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table"
                        and tonumber(decoded.userId) == localUid
                        and (os.time() - (tonumber(decoded.savedAt) or 0)) < 86400
                        and type(decoded.friends) == "table"
                    then
                        for _, fUid in ipairs(decoded.friends) do
                            local nUid = tonumber(fUid)
                            if nUid and nUid > 0 then
                                friendCache[nUid] = true
                            end
                        end
                    end
                end
            end
        end)
    end
    if localUid > 0 then
        task.spawn(function()
            if not State.running or myInitGen ~= initGen then
                return
            end
            local okPages, pages = pcall(function()
                return Players:GetFriendsAsync(localUid)
            end)
            if not State.running or myInitGen ~= initGen then
                return
            end
            if not okPages or not pages then
                return
            end
            local loadedIds = {}
            local freshMap = {}
            local pageCount = 0
            local complete = true
            while pageCount < 50 do
                if not State.running or myInitGen ~= initGen then
                    return
                end
                pageCount = pageCount + 1
                local okCur, items = pcall(function()
                    return pages:GetCurrentPage()
                end)
                if not State.running or myInitGen ~= initGen then
                    return
                end
                if okCur and type(items) == "table" then
                    for _, info in ipairs(items) do
                        local fUid = type(info) == "table" and tonumber(info.Id) or nil
                        if fUid and fUid > 0 and not freshMap[fUid] then
                            freshMap[fUid] = true
                            friendCache[fUid] = true
                            table.insert(loadedIds, fUid)
                        end
                    end
                else
                    complete = false
                    break
                end
                if pages.IsFinished then
                    break
                end
                task.wait(0.15)
                if not State.running or myInitGen ~= initGen then
                    return
                end
                local okNext = pcall(function()
                    pages:AdvanceToNextPageAsync()
                end)
                if not okNext then
                    complete = false
                    break
                end
            end
            if not State.running or myInitGen ~= initGen then
                return
            end
            if not pages.IsFinished then
                complete = false
            end
            if complete then
                for k, v in pairs(friendCache) do
                    if v == true and not freshMap[k] then
                        friendCache[k] = nil
                    end
                end
                for fUid in pairs(freshMap) do
                    friendCache[fUid] = true
                end
                powerIntelCache.friendsAsyncLoaded = true
                if type(writefile) == "function" then
                    ensureCacheDir()
                    local okEnc, json = pcall(function()
                        return HttpService:JSONEncode({
                            userId = localUid,
                            savedAt = os.time(),
                            friends = loadedIds,
                        })
                    end)
                    if okEnc and type(json) == "string" then
                        pcall(writefile, FRIENDS_CACHE_PATH, json)
                    end
                end
            end
        end)
    end

    local plrRemConn = Players.PlayerRemoving:Connect(function(plr)
        if plr and plr.UserId ~= nil then
            local uid = plr.UserId
            if friendCache[uid] == false then
                friendCache[uid] = nil
            end
            friendPending[uid] = nil
            friendRetryAt[uid] = nil
        end
    end)
    table.insert(connections, plrRemConn)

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
            State.isKillingIntentActive = false
        end)
        table.insert(connections, remConn)
    end
end

function State.destroy()
    initGen = initGen + 1
    State.running = false
    State.updateGuardPaused = false
    State.updateGuardInfo = nil
    State.activeTrainStat = nil
    State.activeTrainDualStat = nil
    State.activeTrainReason = nil
    State.longTermTrainStat = nil
    State.lastTrainStat = nil
    State.lastTrainDualStat = nil
    State.lastTrainReason = nil
    State.lastLongTermTrainStat = nil
    State.lastTrainStatAt = 0
    State.hopCount = 0
    State.isCombatEngaged = false
    State.isDumbbellMobSync = false
    State.isCounterAttacking = false
    State.combatStance = "Idle"
    State.isSoulAttacking = false
    State.isKillingIntentActive = false
    State.isQuestTalking = false
    State.questTalkTarget = nil
    State.isRollingPack = false
    State.isRepAmbushing = false
    State.lastLocalSkillCastAt = 0
    State.lastFarmAnchor = nil
    State.remoteCount = 0
    State.uiDodgeHopRequested = false
    State.uiDodgeHopReason = nil
    State.rejoinHookActive = false
    State.isProxDodgeActive = false
    State.isHopShieldActive = false
    State.uiHopHoldActive = false
    State.isUiOpen = false
    State.isRepQuestDetour = false
    State.isRepSafeZoneStaging = false
    State.isBtRetreating = false
    State.activeBtStepLabel = "None"
    State.lastPreWarpAt = 0
    State.lastPreWarpFromZone = nil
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
    mirroredData = {}
    mirroredSkins = {}
    remoteCooldowns = {}
    remoteRateState.timestamps = {}
    actionLockState.owner = nil
    actionLockState.expiresAt = 0
    friendPending = {}
    friendRetryAt = {}
    powerIntelCache.lbMap = {}
    powerIntelCache.fsMap = {}
    powerIntelCache.btMap = {}
    powerIntelCache.ppMap = {}
    powerIntelCache.deepMaps = { tp = {}, fs = {}, bt = {}, pp = {} }
    powerIntelCache.friendsAsyncLoaded = false
    powerIntelCache.boardCounts = { tp = 0, fs = 0, bt = 0, pp = 0 }
    powerIntelCache.lbRefreshedAt = 0
    powerIntelCache.lbCount = 0
    powerIntelCache.observedOffense = {}
    powerIntelCache.deepScan = {
        boardIdx = 1,
        page = 2,
        lastReqAt = 0,
        cooldownUntil = 0,
    }
    powerIntelCache.rankInfoFailedAt = 0
    antiBanStats = {
        nativeTpCount = 0,
        flyGlideCount = 0,
        sleighCruiseCount = 0,
        rawCframeCount = 0,
        emergencyCframeCount = 0,
        punchReachBlockedCount = 0,
        maxRawCframeStuds = 0,
        maxEmergencyStuds = 0,
        lastRawCframeAt = 0,
    }
    v138State = createV138State()
    cachedRankInfo = nil
    lastGuiFallbackAt = 0
    cachedGuiStats = {}
    timeCoinState = {
        coins = 0,
        perCoin = 3600,
        seconds = 0,
        updatedAt = 0,
        loaded = false,
        passes = {},
        rows = {},
        sells = {},
        offers = {},
        lastOfferAt = 0,
    }
    deltaKeyState = {
        loaded = false,
        lastReloadAt = 0,
        renewedAt = 0,
        expiresAt = 0,
        durationSec = DELTA_KEY_DEFAULT_DURATION_SEC,
        source = "untracked",
        updatedAt = 0,
    }
    State.resetRollingSamples()
end

return State
