-- --- Services ---
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local RadarService = {}

RadarService.INSPECT_TOOLTIP = "Uses real replicated MaxHP, multi-signal Power Intel (SPTS_CP/MK, SPTS_Invisible PP, Leaderboard TP), and raw PP Soul thresholds (no spoofable Rank Badge)."

local PVP_SOUL_DRAIN_RATIO = 10
local PVP_SOUL_MELT_RATIO = 111

local LocalPlayer = Players.LocalPlayer
local spectatingPlayer = nil
local spectateState = {
    removingConn = nil,
    charConn = nil,
}

-- --- Player Discovery ---
function RadarService.getPlayerList()
    local myHrp = State.getHRP()
    local list = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            local dist = (myHrp and hrp) and math.floor((hrp.Position - myHrp.Position).Magnitude) or 99999
            local distStr = (dist < 99999) and (tostring(dist) .. "m") or "?"
            local tags = {}
            if KillLogService.isRevengeTarget(plr) then
                table.insert(tags, "[REVENGE]")
            end
            if KillLogService.isBlackListed(plr) then
                table.insert(tags, "[BLACKLIST]")
            end
            if KillLogService.isSameSquadMember(plr) then
                table.insert(tags, "[SQUAD]")
            elseif KillLogService.isAllySquadMember(plr) then
                table.insert(tags, "[ALLY]")
            end
            if KillLogService.isEnemySquadMember(plr) then
                table.insert(tags, "[ENEMY]")
            end
            if State.getPlayerGuardian(plr) ~= nil then
                table.insert(tags, "[GUARDED]")
            end
            local lbTag = State.getPlayerLeaderboardTag(plr)
            if lbTag and type(lbTag.text) == "string" and #lbTag.text > 0 then
                table.insert(tags, lbTag.text)
            end
            if plr:GetAttribute("IsModerator") == true then
                table.insert(tags, "[MOD]")
            end
            local tagSuffix = (#tags > 0) and (" " .. table.concat(tags, " ")) or ""
            local label = string.format("%s (%s)%s", plr.Name, distStr, tagSuffix)
            table.insert(list, {
                player = plr,
                name = plr.Name,
                displayName = plr.DisplayName,
                dist = dist,
                lbTag = lbTag,
                label = label,
            })
        end
    end
    table.sort(list, function(a, b)
        if a.dist ~= b.dist then
            return a.dist < b.dist
        end
        return a.name < b.name
    end)
    return list
end

function RadarService.findPlayerByName(name)
    if not name or #name == 0 then
        return nil
    end
    local stripped = string.gsub(tostring(name), "^%b[]%s*", "")
    local clean = string.match(stripped, "^([^%s]+)") or stripped
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and (plr.Name == clean or plr.DisplayName == clean) then
            return plr
        end
    end
    return nil
end

-- --- Gear Name Formatting ---
local GEAR_NAME_MAP = {
    SPTS_Dumbell_Weight = "Dumbbell",
    SPTS_Dumbbell_Weight = "Dumbbell",
    SPTS_BT_Weight = "Chain",
    SPTS_Weight = "Leg Weight",
    SPTS_InvAcc_Wing = "Wing",
    SPTS_InvAcc_Armor = "Armor",
}

function RadarService.humanizeGearName(rawName)
    local name = tostring(rawName or "")
    if GEAR_NAME_MAP[name] then
        return GEAR_NAME_MAP[name]
    end
    local clean = string.gsub(name, "^SPTS_InvAcc_", "")
    clean = string.gsub(clean, "^SPTS_", "")
    clean = string.gsub(clean, "_AURA$", " Aura")
    clean = string.gsub(clean, "_", " ")
    return clean
end

-- --- Threat Inspector (100% Real Replicated Data) ---
function RadarService.inspectPlayer(plr)
    if not plr or not plr.Parent then
        return nil
    end
    local char = plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local head = char and char:FindFirstChild("Head")
    local myHrp = State.getHRP()

    local ls = plr:FindFirstChild("leaderstats")
    local statusVal = ls and ls:FindFirstChild("Status")
    local statusText = statusVal and tostring(statusVal.Value) or "Unknown"
    local rawRep = plr:GetAttribute("Reputation")
    local repNum = tonumber(rawRep)

    local hp = hum and hum.Health or 0
    local humMaxHp = (hum and hum.MaxHealth and hum.MaxHealth > 0) and hum.MaxHealth or 1
    local hpPct = math.clamp(math.floor((hp / math.max(humMaxHp, 1)) * 100 + 0.5), 0, 100)
    local maxHp = State.getPlayerRealMaxHp(hum)
    local estBT = State.estimatePlayerBTFromMaxHp(plr, maxHp)
    local psTarget = (type(State.getPowerSenseTarget) == "function") and State.getPowerSenseTarget(plr) or nil
    local estTotalPower, rawLog, powerSource = State.getPlayerDecodedPower(plr)
    if psTarget ~= nil then
        powerSource = "power_sense"
        if tonumber(psTarget.power) and tonumber(psTarget.power) > 0 then
            estTotalPower = tonumber(psTarget.power)
        end
    end
    local powerRatio = State.getPlayerPowerRatio(plr)
    local dist = (myHrp and hrp) and math.floor((hrp.Position - myHrp.Position).Magnitude) or -1
    local inSafeZone = (char and char:FindFirstChild("SafeZoneShield") ~= nil) or false
    local hasForceField = (char and char:FindFirstChildOfClass("ForceField") ~= nil) or false
    local invisAttr = plr:GetAttribute("SPTS_Invisible")
    local isInvisible = State.isPlayerInvisible(plr)

    local equipped = {}
    if char then
        for _, child in ipairs(char:GetChildren()) do
            local n = child.Name
            if n == "SPTS_Weight"
                or n == "SPTS_Dumbell_Weight"
                or n == "SPTS_Dumbbell_Weight"
                or n == "SPTS_BT_Weight"
                or string.sub(n, 1, 12) == "SPTS_InvAcc_"
                or (string.sub(n, 1, 5) == "SPTS_" and string.sub(n, -5) == "_AURA")
            then
                table.insert(equipped, n)
            end
        end
    end

    local dmgMult = State.getDamageMultiplier()
    local localFS = State.getStat("FS") * dmgMult
    local rawLocalPP = State.getStat("PP")
    local localPP = rawLocalPP * dmgMult
    local unlocked = Registry.getUnlockedSkills()
    local hasSoul = unlocked and unlocked.SoulAttack == true
    local effectiveOffense = hasSoul and math.max(localFS, rawLocalPP * 0.5) or localFS
    local intel = State.getPlayerPowerIntel(plr)
    local isNemesis = select(1, KillLogService.isNemesis(plr)) == true
    local isBlackListed = KillLogService.isBlackListed(plr) == true
    local isEnemySquadMember = KillLogService.isEnemySquadMember(plr) == true
    local myMaxHp = State.getEffectiveMaxHp()
    local observedDmg = (type(intel) == "table" and tonumber(intel.observedDmg)) or 0
    local enemyInvisPP = type(invisAttr) == "number" and invisAttr > 0 and invisAttr or nil
    local isGlassCannon = (type(intel) == "table" and intel.isGlassCannon == true)
        or (enemyInvisPP ~= nil and estBT > 0 and enemyInvisPP >= estBT * 5)
        or (estTotalPower ~= nil and estBT > 0 and estTotalPower >= estBT * 5)
        or (myMaxHp > 0 and observedDmg >= myMaxHp * 0.15)
    local enemyCanMeltUs = enemyInvisPP ~= nil and rawLocalPP > 0 and enemyInvisPP >= (rawLocalPP * PVP_SOUL_DRAIN_RATIO)
    local intelTop100 = type(intel) == "table" and intel.lbPlace ~= nil and intel.lbPlace <= 100 and intel.isPowerBoard ~= false

    local guardianPlr = State.getPlayerGuardian(plr)
    local senseAlpha = (psTarget and tonumber(psTarget.alpha)) or State.getPowerSenseAlpha(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local isNonAlly = (not State.isFriendCached(plr, false)) and (not KillLogService.isAllySquadMember(plr))
    local topRankedThreat = (lbTag ~= nil) and isNonAlly and (not inSafeZone)
    local oneShotMult = math.max(1.0, tonumber(Config.get("rep_oneshot_mult")) or 5.0)
    local isPowerTop100 = topRankedThreat and lbTag.isPowerBoard ~= false and (tonumber(lbTag.place) or 9999) <= 100
    local verdict = "UNKNOWN"
    local verdictColor = "#94A3B8"
    if inSafeZone or hasForceField then
        verdict = "SAFE ZONE"
        verdictColor = "#60A5FA"
    elseif enemyCanMeltUs then
        verdict = "DANGER (GLASS CANNON)"
        verdictColor = "#F87171"
    elseif isNemesis then
        verdict = "DANGER (NEMESIS)"
        verdictColor = "#F87171"
    elseif isGlassCannon or (myMaxHp > 0 and observedDmg >= myMaxHp * 0.15) then
        verdict = "DANGER (GLASS CANNON)"
        verdictColor = "#F87171"
    elseif intelTop100 or isPowerTop100 or (powerRatio ~= nil and powerRatio >= 1.5) then
        verdict = "DANGER (APEX)"
        verdictColor = "#F87171"
    elseif maxHp > 0 then
        local fsOneShot = localFS >= maxHp * oneShotMult
        local ppMelt = hasSoul and enemyInvisPP ~= nil and rawLocalPP >= (enemyInvisPP * PVP_SOUL_MELT_RATIO)
        if fsOneShot or ppMelt then
            if ppMelt and ((not fsOneShot) or rawLocalPP > localFS) then
                verdict = "YOU CAN MELT (PP)"
            else
                verdict = "YOU CAN 1-SHOT (FS)"
            end
            verdictColor = "#4ADE80"
        elseif localFS >= maxHp * 0.5 then
            verdict = "EVEN FIGHT"
            verdictColor = "#F5B82E"
        else
            verdict = "HIGH REFLECT / DANGER"
            verdictColor = "#F87171"
        end
        if powerRatio ~= nil then
            if powerRatio >= 1.5 and (not fsOneShot) and (not ppMelt) then
                verdict = "DANGER (APEX)"
                verdictColor = "#F87171"
            elseif powerRatio >= 0.5 and isGlassCannon then
                if powerRatio >= 2.0 then
                    verdict = "DANGER (GLASS CANNON)"
                    verdictColor = "#F87171"
                elseif (not ppMelt) and (localFS < maxHp * oneShotMult) then
                    verdict = "EVEN FIGHT"
                    verdictColor = "#F5B82E"
                end
            end
        end
    else
        if (powerRatio ~= nil and powerRatio >= 1.25) or isPowerTop100 or intelTop100 then
            verdict = "DANGER (APEX)"
            verdictColor = "#F87171"
        elseif senseAlpha and senseAlpha > 0 then
            if powerRatio ~= nil and powerRatio < 0.25 and (not isNemesis) and observedDmg <= 0 and (not isBlackListed) and (not isEnemySquadMember) then
                verdict = "YOU CAN 1-SHOT (FS)"
                verdictColor = "#4ADE80"
                powerSource = "power_sense"
            end
        end
    end
    if guardianPlr and guardianPlr ~= LocalPlayer and (not inSafeZone) and (not hasForceField) then
        local gChar = guardianPlr.Character
        local gHum = gChar and gChar:FindFirstChildOfClass("Humanoid")
        local gMaxHp = gHum and State.getPlayerRealMaxHp(gHum) or 0
        local gIntel = State.getPlayerPowerIntel(guardianPlr)
        local gPowerRatio = (type(gIntel) == "table" and gIntel.powerRatio) or State.getPlayerPowerRatio(guardianPlr)
        local gRawInvis = guardianPlr:GetAttribute("SPTS_Invisible")
        local gInvisPP = (type(gIntel) == "table" and tonumber(gIntel.invisPP))
            or ((type(gRawInvis) == "number" and gRawInvis > 0) and gRawInvis or 0)
        local gDangerous = (gMaxHp <= 0)
            or (localFS < (gMaxHp * oneShotMult))
            or (gPowerRatio ~= nil and gPowerRatio >= 0.60)
            or (rawLocalPP > 0 and gInvisPP >= (rawLocalPP * PVP_SOUL_DRAIN_RATIO))
            or (type(gIntel) == "table" and gIntel.isGlassCannon == true)
        if gDangerous then
            if verdict == "YOU CAN 1-SHOT (FS)" or verdict == "YOU CAN MELT (PP)" or verdict == "EVEN FIGHT" then
                verdict = "DANGER (APEX)"
                verdictColor = "#F87171"
            end
        end
    end
    return {
        name = plr.Name,
        displayName = plr.DisplayName,
        status = statusText,
        realRep = repNum,
        hp = hp,
        hpPct = hpPct,
        maxHp = maxHp,
        estBT = estBT,
        estTotalPower = estTotalPower,
        rawLog = rawLog,
        powerSource = powerSource,
        powerRatio = powerRatio,
        isGlassCannon = isGlassCannon,
        enemyCanMeltUs = enemyCanMeltUs,
        effectiveOffense = effectiveOffense,
        dist = dist,
        inSafeZone = inSafeZone,
        isInvisible = isInvisible,
        equipped = equipped,
        verdict = verdict,
        verdictColor = verdictColor,
        guardedBy = guardianPlr and guardianPlr.Name or nil,
        guardianPlayer = guardianPlr,
        powerSenseAlpha = senseAlpha,
        lbTag = lbTag,
        topRankedThreat = topRankedThreat,
    }
end

function RadarService.formatInspectText(plr)
    local info = RadarService.inspectPlayer(plr)
    if not info then
        return '<font color="#94A3B8"><b>No Target Selected</b></font>\nSelect a player to inspect live telemetry.'
    end
    local distStr = (info.dist >= 0) and (tostring(info.dist) .. "m") or "?"
    local readableGear = {}
    for _, raw in ipairs(info.equipped or {}) do
        table.insert(readableGear, RadarService.humanizeGearName(raw))
    end
    local gearStr = (#readableGear > 0) and table.concat(readableGear, ", ") or "None"
    local repStr = info.realRep ~= nil and State.formatNumber(info.realRep) or "Unknown"
    local hpPct = tonumber(info.hpPct) or 0
    local estTpStr = "?"
    if info.estTotalPower ~= nil then
        if info.powerSource == "SPTS_Invisible" then
            estTpStr = ">=" .. State.formatNumber(info.estTotalPower) .. " (BT+PP)"
        else
            estTpStr = State.formatNumber(info.estTotalPower)
        end
    elseif info.estBT ~= nil and info.estBT > 0 then
        estTpStr = "Est. BT: ~" .. State.formatNumber(info.estBT)
    end
    local lbTagMarkup = ""
    if info.lbTag and type(info.lbTag.text) == "string" and #info.lbTag.text > 0 then
        local lbCol = tostring(info.lbTag.tierColor or "#B9C8DC")
        lbTagMarkup = string.format(' <font color="%s"><b>%s</b></font>', lbCol, State.escapeRichText(info.lbTag.text))
    end
    local gcTag = info.isGlassCannon == true and " [GLASS-CANNON]" or ""
    if info.topRankedThreat == true then
        gcTag = gcTag .. " [TOP-1000]"
    end
    if info.guardedBy then
        gcTag = gcTag .. " [GUARDED: " .. State.escapeRichText(info.guardedBy) .. "]"
    end
    if info.powerSenseAlpha and info.powerSenseAlpha > 0 then
        gcTag = gcTag .. " [SENSE]"
    end
    return string.format(
        '<font color="%s"><b>%s (%s) - %s</b></font>%s\nVerdict: <font color="%s"><b>%s</b></font>\nStatus: %s | Rep: %s | SafeZone: %s | Invis: %s\nHP: %d%% (Max %s) | Est. TP: %s%s | Gear: %s',
        info.verdictColor,
        State.escapeRichText(info.name),
        State.escapeRichText(info.displayName),
        distStr,
        lbTagMarkup,
        info.verdictColor,
        State.escapeRichText(info.verdict),
        State.escapeRichText(info.status),
        repStr,
        info.inSafeZone and "Yes" or "No",
        info.isInvisible and "Yes" or "No",
        hpPct,
        State.formatNumber(info.maxHp),
        estTpStr,
        gcTag,
        State.escapeRichText(gearStr)
    )
end

-- --- Spectate & Teleport ---
local function clearSpectateConns()
    if spectateState.removingConn then
        pcall(function()
            spectateState.removingConn:Disconnect()
        end)
        spectateState.removingConn = nil
    end
    if spectateState.charConn then
        pcall(function()
            spectateState.charConn:Disconnect()
        end)
        spectateState.charConn = nil
    end
end

function RadarService.setSpectate(plr)
    local cam = Workspace.CurrentCamera
    if not cam then
        return false
    end
    if not plr or not plr.Character then
        RadarService.stopSpectate()
        return false
    end
    local hum = plr.Character:FindFirstChildOfClass("Humanoid")
    if not hum then
        return false
    end
    clearSpectateConns()
    spectatingPlayer = plr
    spectateState.removingConn = Players.PlayerRemoving:Connect(function(removed)
        if removed == spectatingPlayer then
            RadarService.stopSpectate()
        end
    end)
    spectateState.charConn = plr.CharacterAdded:Connect(function(newChar)
        if spectatingPlayer ~= plr then
            return
        end
        local newHum = newChar:WaitForChild("Humanoid", 5)
        local curCam = Workspace.CurrentCamera
        if spectatingPlayer == plr and newHum and curCam then
            pcall(function()
                curCam.CameraSubject = newHum
            end)
        end
    end)
    pcall(function()
        cam.CameraSubject = hum
    end)
    Watcher.recordAction("RADAR", "Spectating " .. plr.Name)
    return true
end

function RadarService.stopSpectate()
    clearSpectateConns()
    spectatingPlayer = nil
    local cam = Workspace.CurrentCamera
    local myHum = State.getHumanoid()
    if cam and myHum then
        pcall(function()
            cam.CameraSubject = myHum
            cam.CameraType = Enum.CameraType.Custom
        end)
    end
end

function RadarService.tpToPlayer(plr)
    if not plr or not plr.Character then
        return false
    end
    local hrp = plr.Character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        return false
    end
    local targetHum = plr.Character:FindFirstChildOfClass("Humanoid")
    local useSky = (targetHum ~= nil and targetHum.FloorMaterial == Enum.Material.Air) or hrp.Position.Y > 180
    local ok = false
    if useSky then
        ok = Movement.tpTo(CFrame.new(hrp.Position + Vector3.new(0, 4, 4)), { skyPlatform = true })
    else
        ok = Movement.tpTo(CFrame.new(hrp.Position + Vector3.new(0, 4, 4)), { skyPlatform = false })
    end
    if ok then
        Watcher.recordAction("RADAR", "Teleported to " .. plr.Name)
    end
    return ok
end

function RadarService.destroy()
    RadarService.stopSpectate()
end

return RadarService
