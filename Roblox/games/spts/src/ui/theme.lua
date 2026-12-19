-- --- Services ---
local HttpService = game:GetService("HttpService")

-- --- Modules ---
local Config = require("config")
local State = require("state")

-- --- Module ---
local Theme = {
    GOLD = "#F5B82E",
    GREEN = "#34D399",
    BLUE = "#60A5FA",
    RED = "#F87171",
    PURPLE = "#C084FC",
    MUTED = "#94A3B8",
    TEXT = "#F1F5F9",
}

local toggleSyncGuard = false
local hopCacheText = "Last Hop: None"
local hopCacheAt = -100
local HOP_HISTORY_PATH = "GenesisHub/diagnostics/rejoin_history.json"
local HOP_CACHE_TTL = 15

-- --- Formatting & Validation Helpers ---
function Theme.escapeRichText(str)
    return State.escapeRichText(str)
end

function Theme.isFiniteNum(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function elevateIdentity()
    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
    local cur = nil
    if type(getter) == "function" then
        local ok, id = pcall(getter)
        if ok and type(id) == "number" then
            cur = id
        end
    end
    if cur and cur >= 8 then
        return cur
    end
    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
    if type(setter) == "function" then
        if pcall(setter, 8) then
            return 8
        end
        if (not cur or cur < 7) and pcall(setter, 7) then
            return 7
        end
    end
    return cur
end

Theme.ensureIdentity = elevateIdentity

function Theme.enableRichText(label)
    elevateIdentity()
    if type(label) == "table" and label.TextLabel and typeof(label.TextLabel) == "Instance" then
        pcall(function()
            label.TextLabel.RichText = true
        end)
    end
    return label
end

function Theme.isLabelVisible(labelObj)
    local tl = type(labelObj) == "table" and labelObj.TextLabel or nil
    if not tl or typeof(tl) ~= "Instance" or not tl:IsA("GuiObject") then
        return false
    end
    local cur = tl
    while cur and not cur:IsA("ScreenGui") do
        if cur:IsA("GuiObject") and not cur.Visible then
            return false
        end
        cur = cur.Parent
    end
    return true
end

function Theme.cleanMultiMap(val)
    local out = {}
    if type(val) ~= "table" then
        return out
    end
    for k, v in pairs(val) do
        if type(k) == "string" and v == true then
            out[k] = true
        elseif type(k) == "number" and type(v) == "string" then
            out[v] = true
        end
    end
    return out
end

function Theme.multiMapToArray(map)
    local arr = {}
    if type(map) ~= "table" then
        return arr
    end
    for k, v in pairs(map) do
        if type(k) == "string" and v == true then
            table.insert(arr, k)
        elseif type(k) == "number" and type(v) == "string" then
            table.insert(arr, v)
        end
    end
    table.sort(arr)
    return arr
end

function Theme.findOptionByPattern(opts, targetId, pattern)
    if type(opts) ~= "table" or #opts == 0 then
        return nil
    end
    local want = tonumber(targetId)
    if want ~= nil then
        for _, opt in ipairs(opts) do
            local matched = tonumber(string.match(tostring(opt), pattern))
            if matched == want then
                return opt
            end
        end
    end
    return opts[1]
end

function Theme.safeSection(hub, watcher, sectionName, fn)
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    local ok, err = pcall(fn)
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    if not ok then
        if watcher and type(watcher.recordAction) == "function" then
            pcall(watcher.recordAction, "UI_ERR", tostring(sectionName or "Section") .. ": " .. tostring(err))
        end
    end
    return ok, err
end

function Theme.copyText(str)
    local fn = setclipboard or toclipboard or (Clipboard and Clipboard.set)
    if type(fn) ~= "function" then
        return false
    end
    return pcall(fn, tostring(str or ""))
end

-- --- Control Builders ---
function Theme.syncMutuallyExclusiveToggles(hub, activeKey, conflictKeys)
    if toggleSyncGuard then
        return
    end
    toggleSyncGuard = true
    for _, k in ipairs(conflictKeys) do
        if k ~= activeKey then
            Config.set(k, false)
            local t = hub and hub.Toggles and hub.Toggles[k]
            if t and type(t.SetValue) == "function" then
                pcall(t.SetValue, t, false)
            end
        end
    end
    toggleSyncGuard = false
end

function Theme.addToggle(box, idx, text, tooltip, onChange)
    if not box then
        return nil
    end
    elevateIdentity()
    return box:AddToggle(idx, {
        Text = text,
        Default = Config.get(idx) == true,
        Tooltip = tooltip,
        Callback = function(val)
            Config.set(idx, val == true)
            if onChange then
                onChange(val == true)
            end
        end,
    })
end

function Theme.addSlider(box, idx, text, minVal, maxVal, rounding, suffix, onChange, tooltip)
    if not box then
        return nil
    end
    elevateIdentity()
    local def = math.clamp(tonumber(Config.get(idx)) or minVal, minVal, maxVal)
    return box:AddSlider(idx, {
        Text = text,
        Default = def,
        Min = minVal,
        Max = maxVal,
        Rounding = rounding or 0,
        Suffix = suffix or "",
        Compact = false,
        Tooltip = tooltip,
        Callback = function(val)
            local num = tonumber(val) or minVal
            Config.set(idx, num)
            if onChange then
                onChange(num)
            end
        end,
    })
end

function Theme.bindDependency(hub, container, deps)
    if type(container) ~= "table" or type(container.SetupDependencies) ~= "function" then
        return false
    end
    if type(deps) ~= "table" or #deps == 0 then
        return false
    end
    local resolved = {}
    for _, entry in ipairs(deps) do
        if type(entry) == "table" and entry[1] ~= nil and entry[2] ~= nil then
            local elem = entry[1]
            if type(elem) == "string" and hub then
                elem = (hub.Toggles and hub.Toggles[elem]) or (hub.Options and hub.Options[elem]) or nil
            end
            if type(elem) == "table" then
                table.insert(resolved, { elem, entry[2] })
            else
                return false
            end
        end
    end
    if #resolved == 0 then
        return false
    end
    elevateIdentity()
    local ok = pcall(container.SetupDependencies, container, resolved)
    return ok == true
end

-- --- Live ClientPlrData Snapshot Formatters ---
function Theme.getActiveBoostsText()
    local ok, text = pcall(function()
        local data = State.getClientData()
        local inv = type(data) == "table" and data.Inventory or nil
        if type(inv) ~= "table" then
            return "Boosts: Syncing..."
        end
        local parts = {}
        local vip = inv.Vip
        if type(vip) == "table" and vip.HaveVip == true then
            local left = tonumber(vip.TimeLeft) or 0
            local vipStr = left > 0 and ("VIP (" .. State.formatDuration(left) .. ")") or "VIP"
            table.insert(parts, vipStr)
        end
        if inv.X2ShardDrop == true or (tonumber(inv.X2ShardDrop) or 0) > 0 then
            table.insert(parts, "x2 Shard")
        end
        if inv.X2ArmorDropRate == true or (tonumber(inv.X2ArmorDropRate) or 0) > 0 then
            table.insert(parts, "x2 Armor")
        end
        if inv.x2SkillSpeed == true or (tonumber(inv.x2SkillSpeed) or 0) > 0 then
            table.insert(parts, "x2 SkillSpd")
        end
        if #parts == 0 then
            return "Boosts: None active"
        end
        return "Boosts: " .. table.concat(parts, " | ")
    end)
    return (ok and type(text) == "string") and text or "Boosts: N/A"
end

function Theme.getPassiveBonusText()
    local ok, text = pcall(function()
        local data = State.getClientData()
        local pb = type(data) == "table" and data.PassiveBonus or nil
        if type(pb) ~= "table" then
            return "Passive: Syncing..."
        end
        local entries = {
            { key = "FistStrength", tag = "FS" },
            { key = "BodyToughness", tag = "BT" },
            { key = "PsychicPower", tag = "PP" },
            { key = "MaxHealth", tag = "HP" },
            { key = "Damage", tag = "DMG" },
        }
        local parts = {}
        for _, e in ipairs(entries) do
            local v = tonumber(pb[e.key])
            if Theme.isFiniteNum(v) and v > 0 then
                table.insert(parts, string.format("%s +%s", e.tag, State.formatNumber(v)))
            end
        end
        if #parts == 0 then
            return "Passive: None"
        end
        return "Passive: " .. table.concat(parts, " | ")
    end)
    return (ok and type(text) == "string") and text or "Passive: N/A"
end

local function countMapEntries(tbl)
    if type(tbl) ~= "table" then
        return 0
    end
    local n = 0
    for _, v in pairs(tbl) do
        if v ~= nil and v ~= false then
            n = n + 1
        end
    end
    return n
end

function Theme.getEquippedLoadoutText()
    local ok, text = pcall(function()
        local data = State.getClientData()
        if type(data) ~= "table" then
            return "Loadout: Syncing..."
        end
        local eq = type(data.Equipment) == "table" and data.Equipment
            or (type(data.Equipped) == "table" and data.Equipped
            or (type(data.EquippedItems) == "table" and data.EquippedItems or {}))
        local slots = { "Helmet", "Body", "Shoulder", "Hand", "Leg", "Wing", "Aura" }
        local eqParts = {}
        for _, slot in ipairs(slots) do
            local val = eq[slot]
            local name = type(val) == "table" and (val.Name or val.Id or val.ItemId) or val
            if name ~= nil and tostring(name) ~= "" and tostring(name) ~= "None" then
                table.insert(eqParts, string.format("%s=%s", slot, tostring(name)))
            else
                table.insert(eqParts, string.format("%s=-", slot))
            end
        end
        local unlocks = type(data.UnlocksLog) == "table" and data.UnlocksLog or {}
        local setsCount = countMapEntries(unlocks.SetItemLog)
        local itemCount = countMapEntries(unlocks.ItemIndex)
        return string.format(
            "Equipped: %s\nUnlocks: %d Sets | %d Index Items",
            table.concat(eqParts, ", "),
            setsCount,
            itemCount
        )
    end)
    return (ok and type(text) == "string") and text or "Loadout: N/A"
end

function Theme.getLastHopSummary()
    local now = os.clock()
    if (now - hopCacheAt) < HOP_CACHE_TTL then
        return hopCacheText
    end
    hopCacheAt = now
    local ok, res = pcall(function()
        if type(isfile) ~= "function" or type(readfile) ~= "function" then
            return "Last Hop: Unavailable"
        end
        if not isfile(HOP_HISTORY_PATH) then
            return "Last Hop: None recorded"
        end
        local raw = readfile(HOP_HISTORY_PATH)
        if type(raw) ~= "string" or #raw == 0 then
            return "Last Hop: None recorded"
        end
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) ~= "table" or #decoded == 0 then
            return "Last Hop: None recorded"
        end
        local last = decoded[#decoded]
        if type(last) ~= "table" then
            return "Last Hop: None recorded"
        end
        local reason = tostring(last.reason or last.tag or "Hop")
        local rawTs = last.t or last.timestamp
        local numTs = tonumber(rawTs)
        local ts = numTs and os.date("%H:%M:%S", numTs) or tostring(rawTs or "?")
        local plrs = tonumber(last.targetPlaying or last.players)
        if plrs then
            return string.format("Last Hop: %s (%d plrs) @ %s", reason, plrs, ts)
        end
        return string.format("Last Hop: %s @ %s", reason, ts)
    end)
    hopCacheText = (ok and type(res) == "string") and res or "Last Hop: N/A"
    return hopCacheText
end

return Theme
