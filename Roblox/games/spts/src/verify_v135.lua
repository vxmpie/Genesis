-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Constants ---
local HUB_DIR = "GenesisHub"
local DIAG_DIR = "GenesisHub/diagnostics"
local VERIFY_PATH = "GenesisHub/diagnostics/spts_verify_v135.json"
local AUDIT_PROBE_PATH = "GenesisHub/diagnostics/spts_audit_probe.json"

-- --- Module ---
local VerifyV135 = {}

local verifyState = {
    running = false,
    auditRunning = false,
}

-- --- Helpers ---
local function ensureDirs()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR)
        pcall(makefolder, DIAG_DIR)
    end
end

local function isFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function safeCall(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, res = pcall(fn, ...)
    if ok then
        return res
    end
    return nil
end

local function resolveService(svc, key, modulePath)
    local found = svc and svc[key]
    if type(found) == "table" then
        return found
    end
    local okMod, mod = pcall(require, modulePath)
    if okMod and type(mod) == "table" then
        return mod
    end
    return nil
end

local function getEffectsCount()
    local ok, count = pcall(function()
        local fx = Workspace:FindFirstChild("Effects")
        return fx and #fx:GetChildren() or 0
    end)
    if ok and type(count) == "number" then
        return count
    end
    return 0
end

local function getWorkspaceChildCount()
    local ok, count = pcall(function()
        return #Workspace:GetChildren()
    end)
    if ok and type(count) == "number" then
        return count
    end
    return 0
end

local function collectPhase1(trainSvc, dodgeSvc)
    local data = safeCall(State.getClientData)
    local restartGui = {
        exists = false,
        enabled = false,
        okBtnVisible = false,
        okBtnText = "",
    }
    pcall(function()
        local lp = Players.LocalPlayer
        local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
        local gui = pg and pg:FindFirstChild("RestartNoticeGui")
        if gui then
            restartGui.exists = true
            restartGui.enabled = gui:IsA("ScreenGui") and gui.Enabled == true or false
            local okBtn = gui:FindFirstChild("OkBtn", true) or gui:FindFirstChild("OK", true)
            if okBtn and okBtn:IsA("GuiButton") then
                restartGui.okBtnVisible = okBtn.Visible == true
                restartGui.okBtnText = tostring(okBtn.Text or "")
            end
        end
    end)

    local dodgeStats = dodgeSvc and safeCall(dodgeSvc.getStats) or nil
    local liveBt = tonumber(safeCall(State.getStat, "BT")) or 0
    local totalMobs = 0
    local zeroDmgMobs = 0
    pcall(function()
        local monsters = Workspace:FindFirstChild("Monsters")
        if not monsters then
            return
        end
        local zones = safeCall(Registry.getMonsterZones) or {}
        for _, mob in ipairs(monsters:GetChildren()) do
            if mob:IsA("Model") then
                local hum = mob:FindFirstChildOfClass("Humanoid")
                local hrp = mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart
                if hum and hum.Health > 0 then
                    totalMobs = totalMobs + 1
                    local mobPos = hrp and hrp.Position or nil
                    if mobPos and #zones > 0 then
                        local bestZone = nil
                        local bestDist = 280
                        for _, z in ipairs(zones) do
                            if z and z.position then
                                local d = (z.position - mobPos).Magnitude
                                if d <= bestDist then
                                    bestDist = d
                                    bestZone = z
                                end
                            end
                        end
                        local zoneFs = bestZone and (tonumber(bestZone.fs) or 0) or 0
                        local rh = tonumber(bestZone and bestZone.rh)
                        if not rh or rh < 1 then
                            rh = 5
                        end
                        local safeMult = math.max(10, rh * 2.0)
                        if zoneFs > 0 and liveBt > (zoneFs * safeMult) then
                            zeroDmgMobs = zeroDmgMobs + 1
                        end
                    end
                end
            end
        end
    end)

    local lp = Players.LocalPlayer
    local headTransparency = nil
    pcall(function()
        local char = lp and lp.Character
        local head = char and char:FindFirstChild("Head")
        if head and head:IsA("BasePart") then
            headTransparency = head.Transparency
        end
    end)

    return {
        saveLoaded = safeCall(State.isSaveLoaded) == true,
        dataDesynced = safeCall(State.isDataDesynced) == true,
        restartGui = restartGui,
        stealth = {
            isLocalInvisible = safeCall(State.isLocalInvisible) == true,
            invisAttr = lp and lp:GetAttribute("SPTS_Invisible") or nil,
            headTransparency = headTransparency,
        },
        weights = {
            equippedWeight = data and data.EquippedWeight or nil,
            equippedDumbbell = data and (data.EquippedFSWeight or data.FSWeight) or nil,
            equippedChain = data and (data.EquippedBTWeight or data.BTWeight) or nil,
            btRetreat = trainSvc and safeCall(trainSvc.getBtRetreatState) or nil,
            btLadder = trainSvc and safeCall(trainSvc.getBtLadderTelemetry) or nil,
        },
        dodgeZeroDmg = {
            totalLiveMobs = totalMobs,
            zeroDamageMobs = zeroDmgMobs,
            dodgeStats = dodgeStats,
        },
    }
end

local function samplePerfSnapshot(perfSvc)
    local snap = safeCall(Watcher.getPerfSnapshot) or {}
    local pStats = perfSvc and safeCall(perfSvc.getStats) or {}
    return {
        fps = tonumber(snap.fps) or 0,
        ramMB = tonumber(snap.ramMB) or 0,
        renderDisabled = type(pStats) == "table" and pStats.renderDisabled == true or false,
    }
end

local function collectPhase2(perfSvc)
    local before = samplePerfSnapshot(perfSvc)
    local during3dOff = { fps = before.fps, ramMB = before.ramMB }
    local afterRestore = { renderDisabled = before.renderDisabled, fps = before.fps, ramMB = before.ramMB }
    local renderProbeError = nil

    if perfSvc and type(perfSvc.set3dRenderDisabled) == "function" then
        local okProbe, errProbe = pcall(function()
            perfSvc.set3dRenderDisabled(true)
            task.wait(1.5)
            local mid = samplePerfSnapshot(perfSvc)
            during3dOff = { fps = mid.fps, ramMB = mid.ramMB }
        end)
        local okRestore, errRestore = pcall(function()
            perfSvc.set3dRenderDisabled(before.renderDisabled)
            task.wait(1.5)
            local frames = 0
            local elapsed = 0
            local conn = RunService.RenderStepped:Connect(function(dt)
                frames = frames + 1
                elapsed = elapsed + (tonumber(dt) or 0)
            end)
            task.wait(0.8)
            pcall(function()
                conn:Disconnect()
            end)
            local snap = samplePerfSnapshot(perfSvc)
            local instantFps = elapsed > 0 and (frames / elapsed) or snap.fps
            afterRestore = {
                renderDisabled = snap.renderDisabled,
                watcherFps = snap.fps,
                instantFps = math.floor(instantFps * 10) / 10,
                fps = math.max(snap.fps, math.floor(instantFps * 10) / 10),
                ramMB = snap.ramMB,
            }
        end)
        if not okProbe then
            renderProbeError = tostring(errProbe)
        elseif not okRestore then
            renderProbeError = tostring(errRestore)
        end
    end

    local minRecoveredFps = (before.fps > 0 and before.fps < 28) and math.max(10, math.floor(before.fps * 0.80)) or 25
    local fpsRecovered = (before.renderDisabled == true) or (afterRestore.fps >= minRecoveredFps)

    local perfBefore = perfSvc and safeCall(perfSvc.getStats) or {}
    local perfDuringAfk = perfBefore
    local perfAfterRestore = perfBefore
    local alreadyActive = (type(perfBefore) == "table" and perfBefore.potatoApplied == true)
    local afkProbeError = nil

    if perfSvc and type(perfSvc.applyExtremeAfk) == "function" and not alreadyActive then
        local okAfk, errAfk = pcall(function()
            perfSvc.applyExtremeAfk(true)
            task.wait(0.6)
            perfDuringAfk = safeCall(perfSvc.getStats) or {}
        end)
        local okAfkRestore, errAfkRestore = pcall(function()
            perfSvc.applyExtremeAfk(false)
            perfAfterRestore = safeCall(perfSvc.getStats) or {}
        end)
        if not okAfk then
            afkProbeError = tostring(errAfk)
        elseif not okAfkRestore then
            afkProbeError = tostring(errAfkRestore)
        end
    end

    local latestPerf = (type(perfAfterRestore) == "table" and perfAfterRestore) or perfBefore or {}
    return {
        renderProbe = {
            before = before,
            during3dOff = during3dOff,
            afterRestore = afterRestore,
            fpsRecovered = fpsRecovered,
            error = renderProbeError,
        },
        extremeAfkProbe = {
            alreadyActive = alreadyActive,
            before = perfBefore,
            duringAfk = perfDuringAfk,
            afterRestore = perfAfterRestore,
            error = afkProbeError,
        },
        workspaceChildren = getWorkspaceChildCount(),
        effectsChildCount = getEffectsCount(),
        perfStats = {
            nukedCount = tonumber(latestPerf.nukedCount) or 0,
            cpuFxSuppressedCount = tonumber(latestPerf.cpuFxSuppressedCount) or 0,
            staleEffectsPurged = tonumber(latestPerf.staleEffectsPurged) or 0,
        },
        trendHistory = safeCall(Watcher.getTrendHistory) or {},
    }
end

local function collectPhase3(combatSvc, trainSvc, upgradeSvc)
    local cooldowns = {
        DragonBreath = safeCall(Registry.getSkillCooldown, "DragonBreath"),
        QuickSlash = safeCall(Registry.getSkillCooldown, "QuickSlash"),
        PoisonBubble = safeCall(Registry.getSkillCooldown, "PoisonBubble"),
        fastSkillSpeed = safeCall(State.hasFastSkillSpeed) == true,
    }
    local breakpoints = {}
    for _, statCode in ipairs({ "FS", "BT", "PP", "MS", "JF" }) do
        breakpoints[statCode] = safeCall(Registry.getNextTrainingBreakpoint, statCode)
    end
    local trainingEta = trainSvc and safeCall(trainSvc.getActiveZonePushEta) or nil
    local roiStat = State.activeTrainStat
    local tokenRoi = upgradeSvc and safeCall(upgradeSvc.getTokenRoiInfo, roiStat, trainingEta) or nil

    return {
        cooldowns = cooldowns,
        blitzYield = combatSvc and safeCall(combatSvc.getBlitzYieldSummary) or nil,
        breakpoints = breakpoints,
        activeTrainStat = State.activeTrainStat,
        activeTrainReason = State.activeTrainReason,
        trainingEta = trainingEta,
        tokenRoi = tokenRoi,
    }
end

local function collectPhase4(radarSvc, upgradeSvc)
    local lp = Players.LocalPlayer
    local playersAudit = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp then
            local estTP, rawLog, pwrSrc = nil, nil, nil
            local okDec, dTp, dLog, dSrc = pcall(State.getPlayerDecodedPower, plr)
            if okDec then
                estTP, rawLog, pwrSrc = dTp, dLog, dSrc
            end
            local ratio = safeCall(State.getPlayerPowerRatio, plr)
            local insp = radarSvc and safeCall(radarSvc.inspectPlayer, plr) or nil
            local rawCP, rawMK, rawSrc = nil, nil, nil
            local okRaw, cVal, mVal, sVal = pcall(State.getPlayerRawPowerValues, plr)
            if okRaw then
                rawCP, rawMK, rawSrc = cVal, mVal, sVal
            end
            local estBT, hpPerBt = nil, nil
            local okBt, btVal, ratioVal = pcall(State.estimatePlayerBTFromMaxHp, plr, insp and insp.maxHp or nil)
            if okBt then
                estBT, hpPerBt = btVal, ratioVal
            end
            table.insert(playersAudit, {
                name = plr.Name,
                rawCP = rawCP,
                rawMK = rawMK,
                rawSource = rawSrc,
                powerSource = pwrSrc or (insp and insp.powerSource) or "none",
                maxHp = insp and insp.maxHp or safeCall(State.getPlayerRealMaxHp, plr),
                estBT = estBT,
                hpPerBt = hpPerBt,
                estTotalPower = estTP,
                rawLog = rawLog,
                powerRatio = ratio,
                isGlassCannon = insp and insp.isGlassCannon == true or false,
                enemyCanMeltUs = insp and insp.enemyCanMeltUs == true or false,
                verdict = insp and insp.verdict or "",
                inSafeZone = insp and insp.inSafeZone == true or false,
            })
        end
    end

    local myRawCP, myRawMK, myRawSrc = nil, nil, nil
    local myEstTP, myRawLog, myPowerSource = nil, nil, nil
    if lp then
        local okRaw, cVal, mVal, sVal = pcall(State.getPlayerRawPowerValues, lp)
        if okRaw then
            myRawCP, myRawMK, myRawSrc = cVal, mVal, sVal
        end
        local okMy, tpVal, logVal, srcVal = pcall(State.getPlayerDecodedPower, lp)
        if okMy then
            myEstTP = tpVal
            myRawLog = logVal
            myPowerSource = srcVal
        end
    end

    local data = safeCall(State.getClientData)
    local serverAcceptGifts = nil
    if type(data) == "table" and type(data.Settings) == "table" then
        serverAcceptGifts = data.Settings.AcceptGifts
    end

    return {
        serverPowerAudit = {
            leaderboardCacheCount = safeCall(State.getLeaderboardPowerCount) or 0,
            otherPlayers = playersAudit,
            localPlayer = {
                rawCP = myRawCP,
                rawMK = myRawMK,
                rawSource = myRawSrc,
                rawSourceFound = (myRawCP ~= nil and myRawMK ~= nil),
                powerSource = myPowerSource or "none",
                myTP = tonumber(safeCall(State.getStat, "TP")) or 0,
                myMaxHp = tonumber(safeCall(State.getEffectiveMaxHp)) or 0,
                myEstTP = myEstTP,
                myRawLog = myRawLog,
            },
        },
        f2pGuard = {
            configEnabled = Config.get("surv_f2p_guard") == true,
            serverAcceptGifts = serverAcceptGifts,
        },
        timeCoins = {
            configAutoBuy = Config.get("up_auto_buy_x2_skill_speed") == true,
            statusText = upgradeSvc and safeCall(upgradeSvc.getTimeCoinStatusText) or "",
            fastSkillSpeed = safeCall(State.hasFastSkillSpeed) == true,
            raw = safeCall(State.getTimeCoinInfo),
        },
    }
end

local function collectPhase5(combatSvc)
    local unlocked = safeCall(Registry.getUnlockedSkills) or {}
    local unlockedSpecialSkills = {}
    if type(unlocked) == "table" and type(unlocked.SpecialSkills) == "table" then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            local meta = safeCall(Registry.getSpecialSkillMeta, skillId)
            if type(meta) == "table" then
                table.insert(unlockedSpecialSkills, {
                    id = tostring(skillId),
                    clickRange = meta.clickRange,
                    monsterRatio = meta.monsterRatio,
                    cooldown = safeCall(Registry.getSpecialSkillCooldown, skillId) or meta.cooldown,
                })
            end
        end
    end

    local zoneMatrix = {}
    local zones = safeCall(Registry.getMonsterZones) or {}
    for _, z in ipairs(zones) do
        table.insert(zoneMatrix, {
            id = z.id,
            label = tostring(z.label or z.id or ""),
            isSafe = combatSvc and safeCall(combatSvc.isZoneSafe, z) == true or false,
            isSniperEligible = combatSvc and safeCall(combatSvc.isZoneSniperEligible, z, true) == true or false,
        })
    end

    return {
        predictive = {
            configEnabled = Config.get("cb_predictive_combat") == true,
            strategySummary = combatSvc and safeCall(combatSvc.getStrategySummary) or "",
            rates = safeCall(State.getSessionRates),
            mobKills = tonumber(State.mobKills) or 0,
        },
        sniper = {
            configEnabled = Config.get("cb_glass_cannon_sniper") == true,
            stats = combatSvc and safeCall(combatSvc.getSniperStats) or nil,
            unlockedSpecialSkills = unlockedSpecialSkills,
            zoneMatrix = zoneMatrix,
        },
    }
end

local function buildSummaryChecks(report)
    local checks = {}
    local passed = 0
    local failed = 0

    local function record(name, ok, detail)
        local isOk = ok == true
        if isOk then
            passed = passed + 1
        else
            failed = failed + 1
        end
        table.insert(checks, {
            name = name,
            ok = isOk,
            detail = detail,
        })
    end

    local expectedVersion = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0"
    record("versionMatchesBuildInfo", report.meta.version == expectedVersion, report.meta.version)
    if type(report.v1000) == "table" then
        record("v1000PartialPayReady", report.v1000.v1000PartialPayReady == true, report.v1000.v1000PartialPayReady)
        record("v1000Guardian3ArgFixed", report.v1000.v1000Guardian3ArgFixed == true, report.v1000.v1000Guardian3ArgFixed)
        record("v1000TokenGiftKindReady", report.v1000.v1000TokenGiftKindReady == true, report.v1000.v1000TokenGiftKindReady)
        record("v1000F2pBoardParsed", report.v1000.v1000F2pBoardParsed == true, report.v1000.v1000F2pBoardParsed)
        record("v1000PvpGhostStepReady", report.v1000.v1000PvpGhostStepReady == true, report.v1000.v1000PvpGhostStepReady)
        record("v1000ObsidianTurboReady", report.v1000.v1000ObsidianTurboReady == true, report.v1000.instanceCount)
        record("v101ApexHeroReady", report.v1000.v101ApexHeroReady == true, report.v1000.v101ApexHeroReady)
        record("v102MasterHardeningReady", report.v1000.v102MasterHardeningReady == true, report.v1000.v102MasterHardeningReady)
    end
    if type(report.v920) == "table" then
        record("v920SchemaMigrated", report.v920.schemaMigrated == true, report.v920.schemaVersion)
        record("v920PvpClassifierReady", report.v920.pvpClassifierReady == true, report.v920.pvpHunter)
        record("v920PvpSynergyReady", report.v920.pvpSynergyReady == true, report.v920.pvpSynergyReady)
        record("v920HighPopSweetSpotReady", report.v920.highPopSweetSpotReady == true, report.v920.highPopScores)
        record("v920SmartDetourReady", report.v920.smartDetourReady == true, report.v920.smartDetourReady)
    end
    if type(report.v910) == "table" then
        record("v910SchemaMigrated", report.v910.schemaMigrated == true, report.v910.schemaVersion)
        record("v910SmartMsJfPacingReady", report.v910.smartMsJfPacingReady == true, report.v910.msJfPacing)
        record("v910SuperDominoReady", report.v910.superDominoReady == true, report.v910.superDominoReady)
        record("v910NemesisGuardReady", report.v910.nemesisGuardReady == true, report.v910.nemesisGuard)
    end
    if type(report.v900) == "table" then
        record("v900EmpiricalCadenceReady", report.v900.empiricalCadenceReady == true, report.v900.empiricalCadence)
        record("v900GrandmasterBrainReady", report.v900.grandmasterBrainReady == true, report.v900.brainDecision)
        record("v900ThreatTieredProxReady", report.v900.threatTieredProxReady == true, report.v900.aliveInsurance)
        record("v900PvpModesReady", report.v900.pvpModesReady == true, report.v900.pvpModesReady)
        record("v900PassiveKiAndAdaptiveFpsReady", report.v900.passiveKiAndAdaptiveFpsReady == true, report.v900.passiveKiAndAdaptiveFpsReady)
        record("v900TrainYieldMemoryFixed", report.v900.trainYieldMemoryFixed == true, report.v900.trainYieldMemoryFixed)
    end
    if type(report.v890) == "table" then
        record("v890ThermalGovernorReady", report.v890.thermalGovernorReady == true, report.v890.thermalTelemetry)
        record("v890ServerYieldMemoryReady", report.v890.serverYieldMemoryReady == true, report.v890.serverYieldMemory)
        record("v890ServerScorePrefersProvenClean", report.v890.serverScorePrefersProvenClean == true, report.v890.scoreSamples)
    end
    if type(report.v880) == "table" then
        local okV = report.v880
        record("v880CliffSimulatorReady", okV.cliffSimulatorReady == true, okV.cliffSample)
        record("v880PreResetSprintReady", okV.preResetSprintReady == true, okV.sprintStatus)
        record("v880RankGraduationHookReady", okV.rankGraduationHookReady == true, okV.rankGraduationHookReady)
        record("v880HeroCardShowsTp", okV.heroCardShowsTp == true, okV.heroCardShowsTp)
    end
    if type(report.v870) == "table" then
        local fp = type(report.v870.formatPctSamples) == "table" and report.v870.formatPctSamples or {}
        record(
            "v870FormatPctAdaptive",
            fp.zero == "0%" and fp.small == "0.028%" and fp.med == "2.23%" and fp.high == "89.5%" and fp.full == "100%",
            fp
        )
        local dSec = tonumber(report.v870.dailyResetSec) or 0
        local wSec = tonumber(report.v870.weeklyResetSec) or 0
        record(
            "v870ResetGateReady",
            dSec > 0 and dSec <= 86400 and wSec > 0 and wSec <= 604800,
            { daily = dSec, weekly = wSec }
        )
        record(
            "v870NextRankProgressReady",
            type(State.getNextRankProgress) == "function",
            report.v870.nextRankProgress
        )
        record(
            "v870HeroOppStatusReady",
            type(report.v870.heroOppStatus) == "table" and type(report.v870.heroOppStatus.state) == "string",
            report.v870.heroOppStatus
        )
        record(
            "v870GrowthInterval300",
            report.v870.growthIntervalSec == 300,
            report.v870.growthIntervalSec
        )
    end
    if type(report.v860) == "table" then
        record("v860AutoBestReady", report.v860.autoBestLoaded == true and report.v860.autoOptimalOk == true, report.v860.autoBestProfile)
        record("v860LagCatchupReady", report.v860.lagCatchupExported == true, report.v860.lagCatchupActive)
        record("v860RemoteCmdBridgeReady", report.v860.remoteCmdBridgeExported == true, report.v860.remoteCmdBridgeEnabled)
        record("v861CleanTravelInstant", report.v860.travelMode == "Instant (Fast)" or report.v860.travelMode == "Ghost-Step (Safe)", report.v860.travelMode)
        record("v861FallbackBt", report.v860.fallbackStat == "BT", report.v860.fallbackStat)
    end
    if type(report.v850) == "table" then
        record("v850SleighConfigProbe", report.v850.sleighConfigFound == true or report.v850.sleighOwned == false, report.v850.sleighConfigFound)
        record("v850GuardianAutopilotReady", type(report.v850.guardianAutopilot) == "table", report.v850.guardianAutopilot)
        record("v850TimeCoinOfferSummaryReady", type(report.v850.timeCoinOffers) == "table", report.v850.timeCoinOffers)
        record("v850LegacyTrophyStatusReady", type(report.v850.legacyTrophy) == "table", report.v850.legacyTrophy)
    end
    record("selfTestZeroFail", (tonumber(report.health.failed) or 0) == 0, report.health.failed)
    record("zeroRuntimeErrors", (tonumber(report.health.runtimeErrors) or 0) == 0, report.health.runtimeErrors)
    record("immortalShieldZeroDeaths", (tonumber(report.health.deaths) or 0) == 0, report.health.deaths)
    record("fpsRecoveredFrom3dOff", report.phase2.renderProbe.fpsRecovered == true, report.phase2.renderProbe.afterRestore.fps)

    local cd = report.phase3.cooldowns
    local cdOk = isFiniteNumber(cd.DragonBreath) and cd.DragonBreath > 0
        and isFiniteNumber(cd.QuickSlash) and cd.QuickSlash > 0
        and isFiniteNumber(cd.PoisonBubble) and cd.PoisonBubble > 0
    record("cooldownsAligned", cdOk, cd)

    local f2p = report.phase4.f2pGuard
    local f2pOk = (not f2p.configEnabled) or (f2p.serverAcceptGifts == false)
    record("f2pAcceptGiftsDisabled", f2pOk, f2p)

    local lp = report.phase4.serverPowerAudit.localPlayer
    local decodeFinite = false
    if lp.rawSourceFound == true then
        decodeFinite = isFiniteNumber(lp.myEstTP) or isFiniteNumber(lp.myRawLog)
    else
        decodeFinite = isFiniteNumber(lp.myTP)
    end
    record("localPowerDecodeFinite", decodeFinite, lp)

    local pwrSource = tostring(lp.powerSource or "none")
    local lbCacheCount = tonumber(report.phase4.serverPowerAudit.leaderboardCacheCount) or 0
    local anyOtherPlayerDecoded = false
    if type(report.phase4.serverPowerAudit.otherPlayers) == "table" then
        for _, op in ipairs(report.phase4.serverPowerAudit.otherPlayers) do
            if type(op) == "table" and (isFiniteNumber(op.estTotalPower) or (op.powerSource ~= nil and op.powerSource ~= "none")) then
                anyOtherPlayerDecoded = true
                break
            end
        end
    end
    local pwrIntelOk = (pwrSource ~= "none") or (lbCacheCount > 0) or (anyOtherPlayerDecoded == true)
    record("powerIntelSource", pwrIntelOk, {
        source = pwrSource,
        rawSourceFound = lp.rawSourceFound == true,
        leaderboardCacheCount = lbCacheCount,
        anyOtherPlayerDecoded = anyOtherPlayerDecoded,
    })

    local sniperOk = true
    local sniperEnabled = report.phase5.sniper.configEnabled == true
    for _, row in ipairs(report.phase5.sniper.zoneMatrix) do
        if row.isSafe == true and row.isSniperEligible == true then
            sniperOk = false
            break
        end
        if (not sniperEnabled) and row.isSniperEligible == true then
            sniperOk = false
            break
        end
    end
    record("sniperSafeGuardIntact", sniperOk, { enabled = sniperEnabled, zones = #report.phase5.sniper.zoneMatrix })

    local v720 = type(report.v720) == "table" and report.v720 or {}
    local v720p1 = type(v720.phase1) == "table" and v720.phase1 or {}
    local v720stealth = type(v720p1.stealth) == "table" and v720p1.stealth or {}
    record("head9StealthNoFalsePositive", v720stealth.head9Or10FalsePositive ~= true, v720stealth)

    local v720p3 = type(v720.phase3) == "table" and v720.phase3 or {}
    local pwAudit = type(v720p3.piecewiseEtaAudit) == "table" and v720p3.piecewiseEtaAudit or {}
    local pwOk = type(pwAudit.FS) == "table" and isFiniteNumber(pwAudit.FS.piecewiseEtaSec)
        and type(pwAudit.BT) == "table" and isFiniteNumber(pwAudit.BT.piecewiseEtaSec)
        and type(pwAudit.PP) == "table" and isFiniteNumber(pwAudit.PP.piecewiseEtaSec)
    record("piecewiseEtaValid", pwOk, pwAudit)
    record("clampToWorldBoundsAvailable", v720p3.clampToWorldBoundsAvailable == true, v720p3.clampToWorldBoundsAvailable)
    if type(report.v810) == "table" then
        record("universalAlive", report.v810.universalAlive == true, report.v810.universalAlive)
    end
    local activeReason = tostring(report.phase3 and report.phase3.activeTrainReason or "")
    local isQuestPriorityReason = (activeReason == "priority_daily"
        or activeReason == "priority_weekly"
        or activeReason == "priority_main"
        or activeReason == "priority_special")
    local activeGoalObj = (type(pwAudit.activeGoal) == "table" and pwAudit.activeGoal) or nil
    local etaAliveOk = (not isQuestPriorityReason)
        or (activeGoalObj ~= nil and type(activeGoalObj.etaText) == "string" and #activeGoalObj.etaText > 0)
    record("activeQuestEtaAlive", etaAliveOk, {
        activeTrainReason = activeReason,
        etaText = activeGoalObj and activeGoalObj.etaText or nil,
    })

    return checks, passed, failed
end

local function collectV720Audit(phase1, phase3, phase4, combatSvc, meta)
    local p1Stealth = type(phase1) == "table" and type(phase1.stealth) == "table" and phase1.stealth or {}
    local headT = p1Stealth.headTransparency
    local invisAttr = p1Stealth.invisAttr
    local isLocalInv = p1Stealth.isLocalInvisible == true
    local head9Or10FalsePositive = (headT ~= nil and headT >= 0.5 and (invisAttr == nil or invisAttr == 0) and isLocalInv == true)

    local spa = type(phase4) == "table" and type(phase4.serverPowerAudit) == "table" and phase4.serverPowerAudit or {}
    local lpAudit = type(spa.localPlayer) == "table" and spa.localPlayer or {}
    local otherSummary = {}
    if type(spa.otherPlayers) == "table" then
        for _, op in ipairs(spa.otherPlayers) do
            table.insert(otherSummary, {
                name = op.name,
                maxHp = op.maxHp,
                powerSource = op.powerSource,
                verdict = op.verdict,
                enemyCanMeltUs = op.enemyCanMeltUs == true,
            })
        end
    end

    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local fsRateHealth = safeCall(Watcher.getRateHealth)
    local okMov, MovementMod = pcall(require, "movement")
    local clampOk = okMov and type(MovementMod) == "table" and type(MovementMod.clampToWorldBounds) == "function"

    local piecewiseEtaAudit = {}
    local bps = type(phase3) == "table" and type(phase3.breakpoints) == "table" and phase3.breakpoints or {}
    for _, stat in ipairs({ "FS", "BT", "PP" }) do
        local cur = tonumber(safeCall(State.getStat, stat)) or 0
        local bp = bps[stat]
        local bpReq = (type(bp) == "table" and tonumber(bp.req)) or cur
        local targetVal = math.max(cur * 5, bpReq * 2.5)
        local liveRate = (tonumber(rates[stat]) or 0) / 3600
        local estRate = (liveRate <= 0) and (tonumber(safeCall(Registry.estimateStatRatePerSec, stat)) or 0) or 0
        local sampleRate = (liveRate > 0) and liveRate or ((estRate > 0) and estRate or 1)
        local okPw, pwSec, pwInfo = pcall(Registry.estimatePiecewiseEta, stat, targetVal, sampleRate)
        if okPw and type(pwInfo) == "table" then
            piecewiseEtaAudit[stat] = {
                target = targetVal,
                sampleRatePerSec = sampleRate,
                linearEtaSec = pwInfo.linearEtaSec,
                piecewiseEtaSec = pwSec or pwInfo.piecewiseEtaSec,
                savedSec = pwInfo.savedSec,
                jumpCount = pwInfo.jumpCount,
                jumps = pwInfo.jumps,
            }
        else
            piecewiseEtaAudit[stat] = { error = tostring(pwSec) }
        end
    end

    local okQ, questSvc = pcall(require, "services/quest_service")
    local activeGoalEta = (okQ and type(questSvc) == "table" and type(questSvc.getActiveTrainingEta) == "function")
        and safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat)
        or nil
    local okU, upgradeSvc = pcall(require, "services/upgrade_service")
    local activeTokenRoi = (okU and type(upgradeSvc) == "table" and type(upgradeSvc.getTokenRoiInfo) == "function")
        and safeCall(upgradeSvc.getTokenRoiInfo, State.activeTrainStat, activeGoalEta)
        or nil
    if activeGoalEta then
        piecewiseEtaAudit.activeGoal = {
            stat = activeGoalEta.stat,
            questType = activeGoalEta.questType,
            etaText = activeGoalEta.etaText,
            etaSec = activeGoalEta.etaSec,
            linearEtaSec = activeGoalEta.linearEtaSec,
            jumpCount = activeGoalEta.jumpCount,
            nextJumpLabel = activeGoalEta.nextJumpLabel,
        }
    end
    if activeTokenRoi then
        piecewiseEtaAudit.activeTokenRoi = {
            stat = activeTokenRoi.stat,
            effectiveEtaSec = activeTokenRoi.effectiveEtaSec,
            etaSavedSec = activeTokenRoi.etaSavedSec,
            summaryText = activeTokenRoi.summaryText,
        }
    end

    return {
        phase1 = {
            stealth = {
                isLocalInvisible = isLocalInv,
                invisAttr = invisAttr,
                headTransparency = headT,
                head9Or10FalsePositive = head9Or10FalsePositive,
            },
            leaderboardCacheCount = tonumber(spa.leaderboardCacheCount) or 0,
            localPowerSource = lpAudit.powerSource or "none",
            rawLocalPP = tonumber(safeCall(State.getStat, "PP")) or 0,
            otherPlayersSummary = otherSummary,
        },
        phase2 = {
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            dualPerchPair = sniperStats and sniperStats.dualPerchPair or nil,
            dualPerchMidpoint = sniperStats and sniperStats.dualPerchMidpoint == true or false,
            blitzYield = type(phase3) == "table" and phase3.blitzYield or nil,
            fsRateHealth = fsRateHealth,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                BT = tonumber(rates.BT) or 0,
                PP = tonumber(rates.PP) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        phase3 = {
            sniperCatalog = combatSvc and safeCall(combatSvc.getSniperCatalog) or nil,
            piecewiseEtaAudit = piecewiseEtaAudit,
            clampToWorldBoundsAvailable = clampOk == true,
        },
    }
end

local function collectV730Audit(phase3, phase4, combatSvc, upgradeSvc, meta)
    local spa = type(phase4) == "table" and type(phase4.serverPowerAudit) == "table" and phase4.serverPowerAudit or {}
    local lpAudit = type(spa.localPlayer) == "table" and spa.localPlayer or {}
    local otherPlayers = {}
    if type(spa.otherPlayers) == "table" then
        for _, op in ipairs(spa.otherPlayers) do
            table.insert(otherPlayers, {
                name = op.name,
                maxHp = op.maxHp,
                estBT = op.estBT,
                hpPerBt = op.hpPerBt,
                estTotalPower = op.estTotalPower,
                powerSource = op.powerSource,
                verdict = op.verdict,
            })
        end
    end
    local okQ, questSvc = pcall(require, "services/quest_service")
    local activeGoal = (okQ and type(questSvc) == "table" and type(questSvc.getActiveTrainingEta) == "function")
        and safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat)
        or nil
    local okU, upgradeSvc = pcall(require, "services/upgrade_service")
    local roiSvc = (type(upgradeSvc) == "table" and upgradeSvc) or (okU and type(upgradeSvc) == "table" and upgradeSvc) or nil
    local activeTokenRoi = (roiSvc and type(roiSvc.getTokenRoiInfo) == "function")
        and safeCall(roiSvc.getTokenRoiInfo, State.activeTrainStat, activeGoal)
        or nil
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local fsRateHealth = safeCall(Watcher.getRateHealth)
    return {
        powerIntel = {
            leaderboardCacheCount = tonumber(spa.leaderboardCacheCount) or 0,
            otherPlayers = otherPlayers,
            localPlayerSource = lpAudit.powerSource or "none",
        },
        eta = {
            activeGoal = activeGoal,
            activeTokenRoi = activeTokenRoi,
        },
        overdrive = {
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchPair = sniperStats and sniperStats.dualPerchPair or nil,
            dualPerchMidpoint = sniperStats and sniperStats.dualPerchMidpoint == true or false,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            sphereSuppressed = sniperStats and sniperStats.sphereSuppressed == true or false,
            blitzYield = type(phase3) == "table" and phase3.blitzYield or nil,
            fsRateHealth = fsRateHealth,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
    }
end

local function collectV740Audit(phase3, phase4, combatSvc, upgradeSvc, meta)
    local spa = type(phase4) == "table" and type(phase4.serverPowerAudit) == "table" and phase4.serverPowerAudit or {}
    local lpAudit = type(spa.localPlayer) == "table" and spa.localPlayer or {}
    local otherPlayers = {}
    if type(spa.otherPlayers) == "table" then
        for _, op in ipairs(spa.otherPlayers) do
            table.insert(otherPlayers, {
                name = op.name,
                maxHp = op.maxHp,
                estBT = op.estBT,
                estTotalPower = op.estTotalPower,
                powerRatio = op.powerRatio,
                powerSource = op.powerSource,
                verdict = op.verdict,
            })
        end
    end
    local okQ, questSvc = pcall(require, "services/quest_service")
    local activeGoal = (okQ and type(questSvc) == "table" and type(questSvc.getActiveTrainingEta) == "function")
        and safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat)
        or nil
    local activeTokenRoi = (type(upgradeSvc) == "table" and type(upgradeSvc.getTokenRoiInfo) == "function")
        and safeCall(upgradeSvc.getTokenRoiInfo, State.activeTrainStat, activeGoal)
        or nil
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local fsRateHealth = safeCall(Watcher.getRateHealth)
    return {
        hyperCycle = {
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchPair = sniperStats and sniperStats.dualPerchPair or nil,
            dualPerchMidpoint = sniperStats and sniperStats.dualPerchMidpoint == true or false,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            sphereSuppressed = sniperStats and sniperStats.sphereSuppressed == true or false,
            blitzYield = type(phase3) == "table" and phase3.blitzYield or nil,
            fsRateHealth = fsRateHealth,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        powerIntel = {
            leaderboardCacheCount = tonumber(spa.leaderboardCacheCount) or 0,
            localTP = tonumber(lpAudit.myTP) or tonumber(safeCall(State.getStat, "TP")) or 0,
            otherPlayers = otherPlayers,
        },
        eta = {
            activeGoal = activeGoal,
            activeTokenRoi = activeTokenRoi,
        },
    }
end

local function collectV750Audit(phase3, phase4, combatSvc, upgradeSvc, meta)
    local spa = type(phase4) == "table" and type(phase4.serverPowerAudit) == "table" and phase4.serverPowerAudit or {}
    local lpAudit = type(spa.localPlayer) == "table" and spa.localPlayer or {}
    local otherPlayers = {}
    if type(spa.otherPlayers) == "table" then
        for _, op in ipairs(spa.otherPlayers) do
            table.insert(otherPlayers, {
                name = op.name,
                maxHp = op.maxHp,
                estBT = op.estBT,
                hpPerBt = op.hpPerBt,
                estTotalPower = op.estTotalPower,
                powerRatio = op.powerRatio,
                powerSource = op.powerSource,
                verdict = op.verdict,
            })
        end
    end
    local okQ, questSvc = pcall(require, "services/quest_service")
    local activeGoal = (okQ and type(questSvc) == "table" and type(questSvc.getActiveTrainingEta) == "function")
        and safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat)
        or nil
    local activeTokenRoi = (type(upgradeSvc) == "table" and type(upgradeSvc.getTokenRoiInfo) == "function")
        and safeCall(upgradeSvc.getTokenRoiInfo, State.activeTrainStat, activeGoal)
        or nil
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local blitzYield = type(phase3) == "table" and type(phase3.blitzYield) == "table" and phase3.blitzYield or {}
    local visitedZoneIds = {}
    for _, row in ipairs(blitzYield) do
        if type(row) == "table" and (tonumber(row.samples) or 0) > 0 and row.zoneId ~= nil then
            table.insert(visitedZoneIds, row.zoneId)
        end
    end
    local boardCounts = safeCall(State.getLeaderboardBoardCounts) or { tp = tonumber(spa.leaderboardCacheCount) or 0, fs = 0, bt = 0, pp = 0 }
    return {
        proximityWake = {
            visitedZoneCount = #visitedZoneIds,
            visitedZoneIds = visitedZoneIds,
            wakeProbeCount = sniperStats and tonumber(sniperStats.wakeProbeCount) or 0,
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchPair = sniperStats and sniperStats.dualPerchPair or nil,
            dualPerchMidpoint = sniperStats and sniperStats.dualPerchMidpoint == true or false,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            dualPerchUnsupported = sniperStats and sniperStats.dualPerchUnsupported or {},
            blitzYield = blitzYield,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        powerIntel = {
            leaderboardBoardCounts = boardCounts,
            localTP = tonumber(lpAudit.myTP) or tonumber(safeCall(State.getStat, "TP")) or 0,
            otherPlayers = otherPlayers,
        },
        eta = {
            activeGoal = activeGoal,
            activeTokenRoi = activeTokenRoi,
        },
    }
end

local function collectV770Audit(phase3, combatSvc, meta, health)
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local blitzYield = type(phase3) == "table" and type(phase3.blitzYield) == "table" and phase3.blitzYield or {}
    local visitedZoneIds = {}
    for _, row in ipairs(blitzYield) do
        if type(row) == "table" and (tonumber(row.samples) or 0) > 0 and row.zoneId ~= nil then
            table.insert(visitedZoneIds, row.zoneId)
        end
    end
    local lastDeathReport = type(health) == "table" and type(health.lastDeathReport) == "table" and health.lastDeathReport or nil
    local lastDeathKiller = nil
    if lastDeathReport then
        lastDeathKiller = lastDeathReport.reason or lastDeathReport.killer or lastDeathReport.cause
    end
    local unlocked = safeCall(Registry.getUnlockedSkills) or {}
    local specialSkills = type(unlocked.SpecialSkills) == "table" and unlocked.SpecialSkills or {}
    local catalog = combatSvc and safeCall(combatSvc.getSniperCatalog) or {}
    local fsCurrent = tonumber(safeCall(State.getStat, "FS")) or 0
    return {
        zeroDeathShield = {
            skySiegeAlt = sniperStats and tonumber(sniperStats.skySiegeAlt) or 105,
            skySiegeActive = sniperStats and sniperStats.skySiegeActive == true or false,
            skySiegeZoneId = sniperStats and sniperStats.skySiegeZoneId or nil,
            slamReflectBlockedCount = sniperStats and tonumber(sniperStats.slamReflectBlockedCount) or 0,
            mobDodgeCount = tonumber(State.mobDodgeCount) or 0,
            deaths = tonumber(health and health.deaths) or 0,
            griefDeaths = tonumber(health and health.griefDeaths) or 0,
            lastDeathKiller = lastDeathKiller,
        },
        hyperBlitz = {
            visitedZoneCount = #visitedZoneIds,
            visitedZoneIds = visitedZoneIds,
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            wakeProbeCount = sniperStats and tonumber(sniperStats.wakeProbeCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            dualPerchUnsupported = sniperStats and sniperStats.dualPerchUnsupported or {},
            blitzYield = blitzYield,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        frostWraithReadiness = {
            fsCurrent = fsCurrent,
            fsTarget100SxPct = math.min(100, (fsCurrent / 1e23) * 100),
            unlockedSpecialSkills = specialSkills,
            sniperCatalogCount = (type(catalog) == "table" and type(catalog.zones) == "table") and #catalog.zones or 0,
        },
    }
end

local function collectV790Audit(phase3, combatSvc, trainSvc, dodgeSvc, meta, health, upgradeSvc, questSvc)
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local dodgeStats = dodgeSvc and safeCall(dodgeSvc.getStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local blitzYield = type(phase3) == "table" and type(phase3.blitzYield) == "table" and phase3.blitzYield or {}
    local visitedZoneIds = {}
    for _, row in ipairs(blitzYield) do
        if type(row) == "table" and row.zoneId ~= nil then
            table.insert(visitedZoneIds, row.zoneId)
        end
    end
    local unlocked = safeCall(Registry.getUnlockedSkills) or {}
    local specialSkills = type(unlocked.SpecialSkills) == "table" and unlocked.SpecialSkills or {}
    local catalog = combatSvc and safeCall(combatSvc.getSniperCatalog) or {}
    local fsCurrent = tonumber(safeCall(State.getStat, "FS")) or 0
    return {
        sovereignShield = {
            skySiegeAlt = sniperStats and tonumber(sniperStats.skySiegeAlt) or 135,
            skySiegeCooldownPerchAlt = sniperStats and tonumber(sniperStats.skySiegeCooldownPerchAlt) or 210,
            skySiegeOrbitRadius = sniperStats and tonumber(sniperStats.skySiegeOrbitRadius) or 48,
            mobDodgeCount = tonumber(State.mobDodgeCount) or 0,
            uiDodgeCount = tonumber(State.uiDodgeCount) or (dodgeStats and tonumber(dodgeStats.uiDodgeCount)) or 0,
            lastDodgeReason = dodgeStats and dodgeStats.lastReason or nil,
            lastMobDodgeName = dodgeStats and dodgeStats.lastMobName or nil,
            deaths = tonumber(health and health.deaths) or 0,
            griefDeaths = tonumber(health and health.griefDeaths) or 0,
            respawnWalkCount = trainSvc and tonumber(safeCall(trainSvc.getRespawnWalkCount)) or 0,
            deltaKey = safeCall(State.getDeltaKeyStatus, true),
            zeroSafeZoneTraps = {
                survEvadeDest = Config.get("surv_evade_dest"),
                proxTrainAction = Config.get("surv_prox_train_action"),
                proxFarmAction = Config.get("surv_prox_farm_action"),
                isInSafeZone = safeCall(Movement.isInSafeZone) == true,
            },
        },
        blitzCycle = {
            idleBtDipEnabled = sniperStats and sniperStats.idleBtDipEnabled == true or false,
            idleBtDipCount = sniperStats and tonumber(sniperStats.idleBtDipCount) or 0,
            idleBtDipSec = sniperStats and tonumber(sniperStats.idleBtDipSec) or 0,
            perfHideDropVfx = Config.get("perf_hide_drop_vfx") == true,
            perfHideXpPopups = Config.get("perf_hide_xp_popups") == true,
            visitedZoneCount = #visitedZoneIds,
            visitedZoneIds = visitedZoneIds,
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            wakeProbeCount = sniperStats and tonumber(sniperStats.wakeProbeCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            dualPerchUnsupported = sniperStats and sniperStats.dualPerchUnsupported or {},
            blitzYield = blitzYield,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                BT = tonumber(rates.BT) or 0,
                PP = tonumber(rates.PP) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        frostWraithReadiness = {
            fsCurrent = fsCurrent,
            fsTarget100SxPct = math.min(100, (fsCurrent / 1e23) * 100),
            unlockedSpecialSkills = specialSkills,
            sniperCatalogCount = (type(catalog) == "table" and type(catalog.zones) == "table") and #catalog.zones or 0,
        },
        upgradeAllowed = upgradeSvc and safeCall(upgradeSvc.getAllowedStats) or nil,
        longTermStat = questSvc and safeCall(questSvc.getUnderlyingLongTermStat) or nil,
    }
end

local function collectV780Audit(phase3, combatSvc, trainSvc, dodgeSvc, meta, health)
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local dodgeStats = dodgeSvc and safeCall(dodgeSvc.getStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local blitzYield = type(phase3) == "table" and type(phase3.blitzYield) == "table" and phase3.blitzYield or {}
    local visitedZoneIds = {}
    for _, row in ipairs(blitzYield) do
        if type(row) == "table" and row.zoneId ~= nil then
            table.insert(visitedZoneIds, row.zoneId)
        end
    end
    local unlocked = safeCall(Registry.getUnlockedSkills) or {}
    local specialSkills = type(unlocked.SpecialSkills) == "table" and unlocked.SpecialSkills or {}
    local catalog = combatSvc and safeCall(combatSvc.getSniperCatalog) or {}
    local fsCurrent = tonumber(safeCall(State.getStat, "FS")) or 0
    return {
        godmodeShield = {
            skySiegeAlt = sniperStats and tonumber(sniperStats.skySiegeAlt) or 115,
            skySiegeOrbitRadius = sniperStats and tonumber(sniperStats.skySiegeOrbitRadius) or 48,
            mobDodgeCount = tonumber(State.mobDodgeCount) or 0,
            lastDodgeReason = dodgeStats and dodgeStats.lastReason or nil,
            lastMobDodgeName = dodgeStats and dodgeStats.lastMobName or nil,
            deaths = tonumber(health and health.deaths) or 0,
            griefDeaths = tonumber(health and health.griefDeaths) or 0,
            respawnWalkCount = trainSvc and tonumber(safeCall(trainSvc.getRespawnWalkCount)) or 0,
            deltaKey = safeCall(State.getDeltaKeyStatus, true),
            zeroSafeZoneTraps = {
                survEvadeDest = Config.get("surv_evade_dest"),
                proxTrainAction = Config.get("surv_prox_train_action"),
                proxFarmAction = Config.get("surv_prox_farm_action"),
                isInSafeZone = safeCall(Movement.isInSafeZone) == true,
            },
        },
        quadFarm = {
            idleBtDipActive = sniperStats and sniperStats.idleBtDipActive == true or false,
            idleBtDipCount = sniperStats and tonumber(sniperStats.idleBtDipCount) or 0,
            idleBtDipSec = sniperStats and tonumber(sniperStats.idleBtDipSec) or 0,
            perfHideDropVfx = Config.get("perf_hide_drop_vfx") == true,
            perfHideXpPopups = Config.get("perf_hide_xp_popups") == true,
            visitedZoneCount = #visitedZoneIds,
            visitedZoneIds = visitedZoneIds,
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            wakeProbeCount = sniperStats and tonumber(sniperStats.wakeProbeCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            dualPerchUnsupported = sniperStats and sniperStats.dualPerchUnsupported or {},
            blitzYield = blitzYield,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                BT = tonumber(rates.BT) or 0,
                PP = tonumber(rates.PP) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        frostWraithReadiness = {
            fsCurrent = fsCurrent,
            fsTarget100SxPct = math.min(100, (fsCurrent / 1e23) * 100),
            unlockedSpecialSkills = specialSkills,
            sniperCatalogCount = (type(catalog) == "table" and type(catalog.zones) == "table") and #catalog.zones or 0,
        },
    }
end

local function collectV760Audit(phase3, phase4, combatSvc, meta, health)
    local spa = type(phase4) == "table" and type(phase4.serverPowerAudit) == "table" and phase4.serverPowerAudit or {}
    local lpAudit = type(spa.localPlayer) == "table" and spa.localPlayer or {}
    local otherPlayers = {}
    if type(spa.otherPlayers) == "table" then
        for _, op in ipairs(spa.otherPlayers) do
            table.insert(otherPlayers, {
                name = op.name,
                maxHp = op.maxHp,
                estBT = op.estBT,
                hpPerBt = op.hpPerBt,
                powerSource = op.powerSource,
            })
        end
    end
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local rates = safeCall(State.getSessionRates) or {}
    local blitzYield = type(phase3) == "table" and type(phase3.blitzYield) == "table" and phase3.blitzYield or {}
    local visitedZoneIds = {}
    for _, row in ipairs(blitzYield) do
        if type(row) == "table" and (tonumber(row.samples) or 0) > 0 and row.zoneId ~= nil then
            table.insert(visitedZoneIds, row.zoneId)
        end
    end
    local zones = safeCall(Registry.getMonsterZones) or {}
    local z9 = nil
    for _, z in ipairs(zones) do
        if type(z) == "table" and tonumber(z.id) == 9 then
            z9 = {
                fs = tonumber(z.fs) or 0,
                bt = tonumber(z.bt) or 0,
                pp = tonumber(z.pp) or 0,
            }
            break
        end
    end
    local lastDeathReport = type(health) == "table" and type(health.lastDeathReport) == "table" and health.lastDeathReport or nil
    local lastDeathKiller = nil
    if lastDeathReport then
        lastDeathKiller = lastDeathReport.reason or lastDeathReport.killer or lastDeathReport.cause
    end
    local boardCounts = safeCall(State.getLeaderboardBoardCounts) or { tp = tonumber(spa.leaderboardCacheCount) or 0, fs = 0, bt = 0, pp = 0 }
    return {
        immortalShield = {
            skySiegeActive = sniperStats and sniperStats.skySiegeActive == true or false,
            skySiegeZoneId = sniperStats and sniperStats.skySiegeZoneId or nil,
            slamReflectBlockedCount = sniperStats and tonumber(sniperStats.slamReflectBlockedCount) or 0,
            lastPreWarpAt = tonumber(State.lastPreWarpAt) or 0,
            lastPreWarpFromZone = State.lastPreWarpFromZone,
            deaths = tonumber(health and health.deaths) or 0,
            griefDeaths = tonumber(health and health.griefDeaths) or 0,
            lastDeathKiller = lastDeathKiller,
            zone9SafeStats = {
                localFS = tonumber(safeCall(State.getStat, "FS")) or 0,
                localBT = tonumber(safeCall(State.getStat, "BT")) or 0,
                localMaxHP = tonumber(lpAudit.myMaxHp) or tonumber(safeCall(State.getEffectiveMaxHp)) or 0,
                zone9 = z9,
            },
        },
        tightBlitz = {
            visitedZoneCount = #visitedZoneIds,
            visitedZoneIds = visitedZoneIds,
            wakeProbeCount = sniperStats and tonumber(sniperStats.wakeProbeCount) or 0,
            preWarpCount = sniperStats and tonumber(sniperStats.preWarpCount) or 0,
            spawnAnticipationCount = sniperStats and tonumber(sniperStats.spawnAnticipationCount) or 0,
            dualPerchBench = sniperStats and sniperStats.dualPerchBench or nil,
            dualPerchUnsupported = sniperStats and sniperStats.dualPerchUnsupported or {},
            blitzYield = blitzYield,
            sessionRates = {
                FS = tonumber(rates.FS) or 0,
                Shards = tonumber(rates.Shards) or 0,
                Kills = tonumber(rates.Kills) or 0,
            },
            remotesPerMin = meta and tonumber(meta.remotesPerMin) or 0,
        },
        armorCalibration = {
            otherPlayers = otherPlayers,
            leaderboardBoardCounts = boardCounts,
        },
    }
end

-- --- Full Audit Probe (Non-Destructive Read-Only) ---
local function serializeShallowValue(val)
    local t = typeof(val)
    if t == "nil" or t == "boolean" or t == "number" or t == "string" then
        return val
    end
    if t == "Instance" then
        local okFull, full = pcall(function()
            return val:GetFullName()
        end)
        return okFull and full or tostring(val.Name)
    end
    if t == "table" then
        local out = {}
        local count = 0
        for k, v in pairs(val) do
            count = count + 1
            if count > 24 then
                out["__truncated"] = true
                break
            end
            local vt = typeof(v)
            if vt == "table" then
                out[tostring(k)] = "[table]"
            elseif vt == "Instance" then
                out[tostring(k)] = tostring(v.Name)
            elseif vt == "nil" or vt == "boolean" or vt == "number" or vt == "string" then
                out[tostring(k)] = v
            else
                out[tostring(k)] = tostring(v)
            end
        end
        return out
    end
    return tostring(val)
end

local function hasFalseCompleteText(txt)
    if type(txt) ~= "string" then
        return false
    end
    return string.find(txt, "All prioritized quest goals met", 1, true) ~= nil
        or string.find(txt, "All active prioritized goals met", 1, true) ~= nil
        or string.find(txt, "All eligible quests complete", 1, true) ~= nil
        or string.find(txt, "Quest Goals Met", 1, true) ~= nil
end

local function collectQuestEtaAudit(svc, questSvc)
    local qStatus = safeCall(Registry.getQuestDataStatus) or {}
    local pSummary = questSvc and safeCall(questSvc.getPeriodicFilterSummary) or nil
    local rawUnclaimed = { DailyQuest = {}, WeeklyQuest = {} }
    local data = safeCall(State.getClientData)
    local qd = type(data) == "table" and data.QuestData or nil
    if type(qd) == "table" then
        for _, bagKey in ipairs({ "DailyQuest", "WeeklyQuest" }) do
            local bag = qd[bagKey]
            if type(bag) == "table" then
                for qKey, entry in pairs(bag) do
                    if type(entry) == "table" and entry.Claim ~= true then
                        table.insert(rawUnclaimed[bagKey], {
                            key = tostring(qKey),
                            prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0,
                            req = tonumber(entry.req or entry.Req or entry.Max or entry.Goal) or 0,
                            claim = entry.Claim,
                        })
                    end
                end
                table.sort(rawUnclaimed[bagKey], function(a, b)
                    return a.key < b.key
                end)
            end
        end
    end

    local nextTarget = questSvc and safeCall(questSvc.getNextPrioritizedTarget) or nil
    local activeEta = questSvc and safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat) or nil

    local snapMod = resolveService(svc, "TelemetrySnapshot", "ui/telemetry_snapshot")
    local tabCmd = resolveService(svc, "TabCommand", "ui/tab_command")
    local tabTrain = resolveService(svc, "TabTraining", "ui/tab_training")
    local tabProg = resolveService(svc, "TabProgression", "ui/tab_progression")

    local renderedCmd = (snapMod and safeCall(snapMod.formatQuestEtaRichText))
        or (tabCmd and type(tabCmd.formatQuestEtaRichText) == "function" and safeCall(tabCmd.formatQuestEtaRichText))
        or nil
    local renderedTrain = (snapMod and safeCall(snapMod.formatQuestEtaLine))
        or (tabTrain and type(tabTrain.formatQuestEtaLine) == "function" and safeCall(tabTrain.formatQuestEtaLine))
        or nil
    local renderedProg = (snapMod and safeCall(snapMod.formatQuestPriorityRichText))
        or (tabProg and type(tabProg.formatQuestPriorityRichText) == "function" and safeCall(tabProg.formatQuestPriorityRichText))
        or nil

    local synLoadingOut = snapMod and safeCall(snapMod.formatQuestEtaRichText, {
        roiLoaded = true,
        activeStat = State.activeTrainStat,
        eta = {
            stat = nil,
            questType = "Loading",
            questLabel = "Loading Quest Data",
            metadataLoading = true,
        },
        etaError = nil,
    }) or nil

    local synErrOut = snapMod and safeCall(snapMod.formatQuestEtaRichText, {
        roiLoaded = true,
        activeStat = State.activeTrainStat,
        eta = nil,
        etaError = "probe_synthetic_error",
    }) or nil

    local metadataUnloaded = (qStatus.periodicInfoLoaded ~= true)
        or (qStatus.questInfoLoaded ~= true)
        or (type(pSummary) == "table" and pSummary.metadataLoading == true)
    local hasFilteredOrPending = type(pSummary) == "table" and (
        (tonumber(pSummary.totalSkipped) or 0) > 0
        or (tonumber(pSummary.alivePending) or 0) > 0
        or (tonumber(pSummary.disabledMobPending) or 0) > 0
    )

    local unloadedGuardPass = (not metadataUnloaded) or (
        not hasFalseCompleteText(renderedCmd)
        and not hasFalseCompleteText(renderedTrain)
        and not hasFalseCompleteText(renderedProg)
    )
    local filteredGuardPass = (not hasFilteredOrPending) or (
        not hasFalseCompleteText(renderedCmd)
        and not hasFalseCompleteText(renderedTrain)
        and not hasFalseCompleteText(renderedProg)
    )
    local synLoadingPass = (type(synLoadingOut) == "string")
        and (string.find(synLoadingOut, "Loading Quest Data", 1, true) ~= nil)
        and (not hasFalseCompleteText(synLoadingOut))
    local synErrPass = (type(synErrOut) == "string")
        and (string.find(synErrOut, "ETA Error", 1, true) ~= nil)
        and (not hasFalseCompleteText(synErrOut))

    return {
        questDataStatus = qStatus,
        periodicFilterSummary = pSummary,
        rawUnclaimedKeys = rawUnclaimed,
        nextPrioritizedTarget = nextTarget,
        activeTrainingEta = activeEta,
        renderedHud = {
            tabCommand = renderedCmd,
            tabTraining = renderedTrain,
            tabProgression = renderedProg,
        },
        syntheticAssertions = {
            unloadedMetadataNoFalseComplete = unloadedGuardPass,
            etaFilteredOrPendingNoFalseComplete = filteredGuardPass,
            syntheticLoadingRendersLoading = synLoadingPass,
            syntheticErrorRendersError = synErrPass,
            syntheticLoadingOutput = synLoadingOut,
            syntheticErrorOutput = synErrOut,
        },
    }
end

local function collectSkillRatioProbe()
    local localPP = tonumber(safeCall(State.getStat, "PP")) or 0
    local localFS = tonumber(safeCall(State.getStat, "FS")) or 0
    local zones = safeCall(Registry.getMonsterZones) or {}
    local spawns = Workspace:FindFirstChild("MonsterSpawns")
    local rows = {}

    for _, z in ipairs(zones) do
        if type(z) == "table" then
            local id = tonumber(z.id) or 0
            local zPP = tonumber(z.pp) or 0
            local zBT = tonumber(z.bt) or 0
            local zFS = tonumber(z.fs) or 0
            local signs = {}
            if spawns then
                local folder = z.folder or spawns:FindFirstChild(tostring(id))
                if folder then
                    pcall(function()
                        for _, desc in ipairs(folder:GetDescendants()) do
                            if desc:IsA("TextLabel") then
                                local gui = desc:FindFirstAncestorWhichIsA("SurfaceGui")
                                    or desc:FindFirstAncestorWhichIsA("BillboardGui")
                                if gui then
                                    local txt = tostring(desc.Text or "")
                                    if #txt > 0 then
                                        local low = string.lower(txt)
                                        if string.find(low, "sword", 1, true)
                                            or string.find(low, "array", 1, true)
                                            or string.find(low, "diff", 1, true)
                                            or string.find(low, "pp", 1, true)
                                            or string.find(low, "bt", 1, true)
                                            or string.find(low, "fs", 1, true)
                                            or #signs < 4
                                        then
                                            table.insert(signs, string.sub(txt, 1, 120))
                                            if #signs >= 12 then
                                                break
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end)
                end
            end
            table.insert(rows, {
                id = id,
                name = tostring(z.name or z.label or id),
                isEventZone = (z.isEventZone == true) or (id >= 100),
                localPP = localPP,
                zonePP = zPP,
                ppRatio = (zPP > 0) and (localPP / zPP) or nil,
                localFS = localFS,
                zoneBT = zBT,
                fsBtRatio = (zBT > 0) and (localFS / zBT) or nil,
                zoneFS = zFS,
                fsFsRatio = (zFS > 0) and (localFS / zFS) or nil,
                worldSigns = signs,
            })
        end
    end

    return {
        localPP = localPP,
        localFS = localFS,
        zones = rows,
    }
end

local function snapshotFxFolders()
    local effects = Workspace:FindFirstChild("Effects")
    local slWs = Workspace:FindFirstChild("SkillLooks")
    local slFx = effects and effects:FindFirstChild("SkillLooks") or nil
    local sl = slWs or slFx
    local effectsCount = 0
    local slCount = 0
    if effects then
        pcall(function()
            effectsCount = #effects:GetChildren()
        end)
    end
    if sl then
        pcall(function()
            slCount = #sl:GetChildren()
        end)
    end
    return {
        effectsExists = effects ~= nil,
        effectsChildCount = effectsCount,
        skillLooksExists = sl ~= nil,
        skillLooksParent = sl and (sl.Parent and sl.Parent.Name or "Workspace") or nil,
        skillLooksChildCount = slCount,
    }
end

local function runTimedObservers()
    local beamBefore = snapshotFxFolders()
    local conns = {}
    local tracked = {}
    local observedCount = 0
    local frameMs = {}
    local fpsFrames = 0
    local fpsElapsed = 0
    local startAt = os.clock()
    local FPS_WINDOW_SEC = 2.0
    local BEAM_WINDOW_SEC = 3.5

    local function isBeamOrLookName(name)
        local low = string.lower(tostring(name or ""))
        return string.find(low, "look", 1, true) ~= nil
            or string.find(low, "monsterbeam", 1, true) ~= nil
            or string.find(low, "beam", 1, true) ~= nil
    end

    local function trackPart(inst)
        if not inst then
            return
        end
        local parts = {}
        if inst:IsA("BasePart") then
            if isBeamOrLookName(inst.Name) or (inst.Parent and isBeamOrLookName(inst.Parent.Name)) then
                table.insert(parts, inst)
            end
        elseif isBeamOrLookName(inst.Name) then
            pcall(function()
                for _, d in ipairs(inst:GetDescendants()) do
                    if d:IsA("BasePart") then
                        table.insert(parts, d)
                        if #parts >= 4 then
                            break
                        end
                    end
                end
            end)
        end
        for _, p in ipairs(parts) do
            if not tracked[p] then
                observedCount = observedCount + 1
                if observedCount <= 20 then
                    local okPath, pPath = pcall(function()
                        return p:GetFullName()
                    end)
                    tracked[p] = {
                        name = p.Name,
                        path = okPath and pPath or p.Name,
                        firstPos = p.Position,
                        lastPos = p.Position,
                        maxPosDelta = 0,
                        maxSpeed = 0,
                    }
                end
            end
        end
    end

    local function attachChildAdded(container)
        if not container then
            return
        end
        local okConn, conn = pcall(function()
            return container.ChildAdded:Connect(function(child)
                pcall(trackPart, child)
            end)
        end)
        if okConn and conn then
            table.insert(conns, conn)
        end
    end

    local okObs = pcall(function()
        local fx = Workspace:FindFirstChild("Effects")
        local slWs = Workspace:FindFirstChild("SkillLooks")
        local slFx = fx and fx:FindFirstChild("SkillLooks") or nil
        attachChildAdded(fx)
        attachChildAdded(slWs)
        if slFx and slFx ~= slWs then
            attachChildAdded(slFx)
        end
        local wsConn = Workspace.ChildAdded:Connect(function(child)
            if child and (child.Name == "SkillLooks" or child.Name == "Effects") then
                attachChildAdded(child)
            end
        end)
        table.insert(conns, wsConn)

        local hbConn = RunService.Heartbeat:Connect(function(dt)
            local stepDt = math.max(0.001, tonumber(dt) or 0.016)
            for part, info in pairs(tracked) do
                if part and part.Parent then
                    local curPos = part.Position
                    local dFirst = (curPos - info.firstPos).Magnitude
                    if dFirst > info.maxPosDelta then
                        info.maxPosDelta = dFirst
                    end
                    local dStep = (curPos - info.lastPos).Magnitude / stepDt
                    local vel = 0
                    pcall(function()
                        vel = part.AssemblyLinearVelocity.Magnitude
                    end)
                    local speed = math.max(dStep, tonumber(vel) or 0)
                    if speed > info.maxSpeed then
                        info.maxSpeed = speed
                    end
                    info.lastPos = curPos
                end
            end
        end)
        table.insert(conns, hbConn)

        local rsConn = RunService.RenderStepped:Connect(function(dt)
            local elapsed = os.clock() - startAt
            if elapsed <= FPS_WINDOW_SEC then
                local d = tonumber(dt) or 0
                if d > 0 then
                    fpsFrames = fpsFrames + 1
                    fpsElapsed = fpsElapsed + d
                    table.insert(frameMs, d * 1000)
                end
            end
        end)
        table.insert(conns, rsConn)

        task.wait(BEAM_WINDOW_SEC)
    end)

    for _, c in ipairs(conns) do
        pcall(function()
            c:Disconnect()
        end)
    end

    local beamAfter = snapshotFxFolders()
    beamAfter.skillLooksSurvived = (not beamBefore.skillLooksExists) or (beamAfter.skillLooksExists == true)

    local samples = {}
    for _, info in pairs(tracked) do
        table.insert(samples, {
            name = info.name,
            path = info.path,
            maxSpeed = math.floor(info.maxSpeed * 10) / 10,
            maxPosDelta = math.floor(info.maxPosDelta * 10) / 10,
        })
    end

    table.sort(frameMs)
    local avgFps = (fpsElapsed > 0) and (math.floor((fpsFrames / fpsElapsed) * 10) / 10) or 0
    local p95Idx = (#frameMs > 0) and math.min(#frameMs, math.max(1, math.ceil(#frameMs * 0.95))) or 0
    local p95FrameMs = (p95Idx > 0) and (math.floor(frameMs[p95Idx] * 100) / 100) or 0
    local maxFrameMs = (#frameMs > 0) and (math.floor(frameMs[#frameMs] * 100) / 100) or 0

    return {
        before = beamBefore,
        after = beamAfter,
        observerOk = okObs == true,
        windowSec = BEAM_WINDOW_SEC,
        observedCount = observedCount,
        observedSamples = samples,
    }, {
        sampleSec = FPS_WINDOW_SEC,
        frames = fpsFrames,
        avgFps = avgFps,
        p95FrameMs = p95FrameMs,
        maxFrameMs = maxFrameMs,
    }
end

local function collectBtChain3Probe()
    local cds = safeCall(Registry.getCDS)
    local rawBtWeight3 = nil
    if type(cds) == "table" and type(cds.BT_Weight) == "table" then
        local entry = cds.BT_Weight["3"] or cds.BT_Weight[3]
        if entry ~= nil then
            rawBtWeight3 = serializeShallowValue(entry)
        end
    end

    local labels = {}
    pcall(function()
        local map = Workspace:FindFirstChild("Map")
        if not map then
            return
        end
        for _, desc in ipairs(map:GetDescendants()) do
            if desc:IsA("TextLabel") then
                local txt = tostring(desc.Text or "")
                if #txt > 0 then
                    local low = string.lower(txt)
                    local pathStr = ""
                    pcall(function()
                        pathStr = string.lower(desc:GetFullName())
                    end)
                    local isBtContext = string.find(pathStr, "bt", 1, true) ~= nil
                        or string.find(pathStr, "body", 1, true) ~= nil
                        or string.find(low, "chain", 1, true) ~= nil
                    if isBtContext and (
                        string.find(low, "chain", 1, true) ~= nil
                        or string.find(low, "iii", 1, true) ~= nil
                        or string.find(low, "3", 1, true) ~= nil
                    ) then
                        table.insert(labels, {
                            path = desc:GetFullName(),
                            text = string.sub(txt, 1, 140),
                        })
                        if #labels >= 40 then
                            return
                        end
                    end
                end
            end
        end
    end)

    return {
        rawBtWeight3 = rawBtWeight3,
        worldChainLabels = labels,
    }
end

local function collectRuntimeHealthProbe(perfSvc, fpsSample)
    local data = safeCall(State.getClientData)
    local acceptGifts = nil
    if type(data) == "table" and type(data.Settings) == "table" then
        acceptGifts = data.Settings.AcceptGifts
    end
    local f2pCount = 0
    local actions = safeCall(Watcher.getRecentActions) or {}
    for _, entry in ipairs(actions) do
        if type(entry) == "table" and type(entry.detail) == "string" then
            if string.find(entry.detail, "F2P Guard enforced", 1, true) ~= nil then
                f2pCount = f2pCount + 1
            end
        end
    end
    local errTotal, errBuckets = Watcher.getRuntimeErrorTotal()
    return {
        fpsSample = fpsSample,
        perfStats = perfSvc and safeCall(perfSvc.getStats) or nil,
        acceptGifts = acceptGifts,
        f2pGuardEnforcedCount = f2pCount,
        rejoinHookActive = State.rejoinHookActive == true,
        runtimeErrorTotal = tonumber(errTotal) or 0,
        runtimeErrorBuckets = tonumber(errBuckets) or 0,
    }
end

local function collectPvpAndOpportunityProbe()
    local unlocked = safeCall(Registry.getUnlockedSkills) or {}
    local specialMeta = {}
    if type(unlocked) == "table" and type(unlocked.SpecialSkills) == "table" then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            table.insert(specialMeta, {
                id = tostring(skillId),
                meta = safeCall(Registry.getSpecialSkillMeta, skillId),
            })
        end
    end

    local incompleteSets = {}
    local highlightedMissing = {}
    local huntList = safeCall(Registry.getHuntIndexStatus) or {}
    for _, s in ipairs(huntList) do
        if type(s) == "table" and s.claimed ~= true then
            local missing = type(s.missingPieces) == "table" and s.missingPieces or {}
            local hasBody10 = false
            for _, piece in ipairs(missing) do
                if tostring(piece) == "Body10" or string.find(tostring(piece), "Body10", 1, true) ~= nil then
                    hasBody10 = true
                    table.insert(highlightedMissing, {
                        setId = s.id,
                        setName = s.name,
                        piece = tostring(piece),
                    })
                end
            end
            table.insert(incompleteSets, {
                id = s.id,
                name = s.name,
                areaName = s.areaName,
                owned = s.owned,
                total = s.total,
                missingPieces = missing,
                hasBody10 = hasBody10,
                isEventSet = s.isEventSet == true,
            })
        end
    end

    return {
        unlockedSpecialSkills = specialMeta,
        rankTokenPerMin = safeCall(State.getRankTokenPerMin),
        reputationBonus = safeCall(State.getReputationBonusInfo),
        guardian = safeCall(State.getGuardianInfo),
        timeCoin = safeCall(State.getTimeCoinInfo),
        incompleteHuntSets = incompleteSets,
        highlightedMissing = highlightedMissing,
    }
end

-- --- Public API ---
function VerifyV135.runFullAuditProbe(services)
    if verifyState.auditRunning then
        return false, "Full Audit Probe already running", nil
    end
    verifyState.auditRunning = true

    local okRun, okOut, summaryOut, reportOut = pcall(function()
        local svc = type(services) == "table" and services or {}
        local perfSvc = resolveService(svc, "PerfService", "services/perf_service")
        local questSvc = resolveService(svc, "QuestService", "services/quest_service")
        local t0 = os.clock()

        local questEtaAudit = collectQuestEtaAudit(svc, questSvc)
        local skillRatioProbe = collectSkillRatioProbe()
        local monsterBeamProbe, fpsSample = runTimedObservers()
        local btChain3Probe = collectBtChain3Probe()
        local runtimeHealthProbe = collectRuntimeHealthProbe(perfSvc, fpsSample)
        local pvpAndOpportunityProbe = collectPvpAndOpportunityProbe()

        local checks = questEtaAudit.syntheticAssertions or {}
        local passed = 0
        local failed = 0
        for _, v in pairs(checks) do
            if type(v) == "boolean" then
                if v then
                    passed = passed + 1
                else
                    failed = failed + 1
                end
            end
        end
        if monsterBeamProbe.after.skillLooksSurvived == true then
            passed = passed + 1
        else
            failed = failed + 1
        end

        local report = {
            app = "SPTS",
            version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0",
            commit = (okBi and type(BuildInfo) == "table" and BuildInfo.commit) or "dev",
            placeVersion = tonumber(game.PlaceVersion) or 0,
            timestamp = os.date("%Y-%m-%d %H:%M:%S"),
            runtimeSec = math.floor((os.clock() - t0) * 100) / 100,
            questEtaAudit = questEtaAudit,
            skillRatioProbe = skillRatioProbe,
            monsterBeamProbe = monsterBeamProbe,
            btChain3Probe = btChain3Probe,
            runtimeHealthProbe = runtimeHealthProbe,
            pvpAndOpportunityProbe = pvpAndOpportunityProbe,
            passed = passed,
            failed = failed,
        }

        local savedPath = nil
        if type(writefile) == "function" then
            ensureDirs()
            local okEnc, json = pcall(function()
                return HttpService:JSONEncode(report)
            end)
            if okEnc and type(json) == "string" then
                local okWrite = pcall(writefile, AUDIT_PROBE_PATH, json)
                if okWrite then
                    savedPath = AUDIT_PROBE_PATH
                end
            end
        end

        local summary = string.format(
            "Full Audit Probe: %d/%d passed (%d failed)%s",
            passed,
            passed + failed,
            failed,
            savedPath and (" -> " .. savedPath) or ""
        )
        Watcher.recordAction("AUDIT_PROBE", summary)
        return failed == 0, summary, report
    end)

    verifyState.auditRunning = false
    if not okRun then
        local errMsg = "Full Audit Probe error: " .. tostring(okOut)
        Watcher.recordAction("AUDIT_PROBE_ERR", errMsg)
        return false, errMsg, nil
    end
    return okOut, summaryOut, reportOut
end

local function collectV870Audit(svc, questSvc)
    local repSvc = resolveService(svc, "RepService", "services/rep_service")
    local dailyResetSec = (questSvc and type(questSvc.getSecondsUntilPeriodicReset) == "function")
        and (tonumber(safeCall(questSvc.getSecondsUntilPeriodicReset, "Daily")) or 0)
        or 0
    local weeklyResetSec = (questSvc and type(questSvc.getSecondsUntilPeriodicReset) == "function")
        and (tonumber(safeCall(questSvc.getSecondsUntilPeriodicReset, "Weekly")) or 0)
        or 0
    return {
        formatPctSamples = {
            zero = State.formatPct(0),
            tiny = State.formatPct(0.0042),
            small = State.formatPct(0.028),
            med = State.formatPct(2.234),
            high = State.formatPct(89.54),
            full = State.formatPct(100),
        },
        dailyResetSec = dailyResetSec,
        weeklyResetSec = weeklyResetSec,
        nextRankProgress = safeCall(State.getNextRankProgress),
        heroOppStatus = (repSvc and type(repSvc.getHeroOppStatus) == "function") and safeCall(repSvc.getHeroOppStatus) or nil,
        growthIntervalSec = 300,
        btSameChainOscillator = Config.get("tr_bt_same_chain_oscillator") ~= false,
        resetGateEnabled = Config.get("q_periodic_reset_gate") ~= false,
        evRoutingEnabled = Config.get("q_periodic_ev_routing") ~= false,
    }
end

local function collectV880Audit(svc, upgradeSvc, questSvc)
    local repSvc = resolveService(svc, "RepService", "services/rep_service")
    local snapMod = resolveService(svc, "TelemetrySnapshot", "ui/telemetry_snapshot")
    local heroMetrics = ""
    if type(snapMod) == "table" and type(snapMod.resolveHeroState) == "function" then
        local okH, hero = pcall(snapMod.resolveHeroState)
        if okH and type(hero) == "table" then
            heroMetrics = tostring(hero.metrics or "")
        end
    end
    local cliffSample = (upgradeSvc and type(upgradeSvc.evaluateMultiBuyCliff) == "function")
        and safeCall(upgradeSvc.evaluateMultiBuyCliff, State.activeTrainStat or "BT", { "FS", "BT", "PP" })
        or nil
    local sprintStatus = (questSvc and type(questSvc.getSprintStatus) == "function")
        and safeCall(questSvc.getSprintStatus)
        or nil
    return {
        cliffSimulatorReady = (upgradeSvc ~= nil and type(upgradeSvc.evaluateMultiBuyCliff) == "function" and type(cliffSample) == "table"),
        cliffSample = cliffSample,
        preResetSprintReady = (questSvc ~= nil and type(questSvc.getSprintStatus) == "function" and type(sprintStatus) == "table"),
        sprintStatus = sprintStatus,
        rankGraduationHookReady = (repSvc ~= nil and type(repSvc.notifyRankChanged) == "function"),
        heroCardShowsTp = (string.find(heroMetrics, "TP ", 1, true) ~= nil),
    }
end

local function collectV890Audit(trainSvc)
    local evalThermal = trainSvc and trainSvc.evaluateBtThermalDecision
    local thermalSamples = nil
    local thermalDecisionOk = false
    if type(evalThermal) == "function" then
        local dHold, sHold = evalThermal(100, 100, 1)
        local dWarn, sWarn = evalThermal(95, 100, 0)
        local dDem2, sDem2 = evalThermal(95, 100, 1)
        local dDemFast, sDemFast = evalThermal(80, 100, 0)
        local dNoBase, sNoBase = evalThermal(100, 0, 0)
        thermalSamples = {
            hold = { dHold, sHold },
            warn = { dWarn, sWarn },
            demoteStreak = { dDem2, sDem2 },
            demoteSevere = { dDemFast, sDemFast },
            noBaseline = { dNoBase, sNoBase },
        }
        thermalDecisionOk = (dHold == "HOLD" and sHold == 0)
            and (dWarn == "WARN" and sWarn == 1)
            and (dDem2 == "DEMOTE" and sDem2 == 0)
            and (dDemFast == "DEMOTE" and sDemFast == 0)
            and (dNoBase == "NO_BASELINE" and sNoBase == 0)
    end
    local btLadder = (trainSvc and type(trainSvc.getBtLadderTelemetry) == "function")
        and safeCall(trainSvc.getBtLadderTelemetry)
        or nil
    local yieldSummary = (trainSvc and type(trainSvc.getServerYieldMemorySummary) == "function")
        and safeCall(trainSvc.getServerYieldMemorySummary)
        or nil
    local scoreFn = trainSvc and trainSvc.computeServerCandidateScore
    local scorePrefersClean = false
    local scoreSamples = nil
    if type(scoreFn) == "function" then
        local nowTs = os.time()
        local mockMap = {
            clean_srv = { expiresAt = nowTs + 3600, durationSec = 900, shardsPerHr = 5000, killsPerHr = 2000, griefCount = 0, hopCount = 0 },
            grief_srv = { expiresAt = nowTs + 3600, durationSec = 600, shardsPerHr = 1000, killsPerHr = 500, griefCount = 1, hopCount = 0 },
        }
        local sClean = scoreFn({ id = "clean_srv", playing = 5, ping = 80 }, mockMap, nowTs)
        local sUnverified = scoreFn({ id = "fresh_srv", playing = 5, ping = 80 }, mockMap, nowTs)
        local sGrief = scoreFn({ id = "grief_srv", playing = 5, ping = 80 }, mockMap, nowTs)
        scoreSamples = { clean = sClean, unverified = sUnverified, grief = sGrief }
        scorePrefersClean = isFiniteNumber(sClean) and isFiniteNumber(sUnverified) and isFiniteNumber(sGrief)
            and (sClean < sUnverified) and (sUnverified < sGrief)
    end
    return {
        thermalGovernorEnabled = Config.get("tr_bt_thermal_governor") ~= false,
        thermalGovernorReady = (type(evalThermal) == "function" and thermalDecisionOk == true and type(btLadder) == "table" and type(btLadder.thermal) == "table"),
        thermalSamples = thermalSamples,
        thermalTelemetry = type(btLadder) == "table" and btLadder.thermal or nil,
        serverYieldMemoryEnabled = Config.get("surv_hop_yield_memory") ~= false,
        serverYieldMemoryReady = (type(scoreFn) == "function" and type(yieldSummary) == "table"),
        serverYieldMemory = yieldSummary,
        serverScorePrefersProvenClean = scorePrefersClean,
        scoreSamples = scoreSamples,
    }
end

local function collectV900Audit(svc, trainSvc, combatSvc, perfSvc, gearSvc)
    local gSvc = gearSvc or resolveService(svc, "GearService", "services/gear_service")
    local empiricalReady = type(Registry.computeTheoreticalBaseRate) == "function"
        and type(Registry.getEmpiricalCadence) == "function"
        and type(Registry.recordEmpiricalCadence) == "function"
        and type(Registry.getEmpiricalCadenceSnapshot) == "function"
    local empiricalSnap = safeCall(Registry.getEmpiricalCadenceSnapshot)

    local okBrain, brainSvc = pcall(require, "services/brain_service")
    local brainReady = okBrain and type(brainSvc) == "table"
        and type(brainSvc.evaluateDominoSnipe) == "function"
        and type(brainSvc.evaluateQuestLoanUpgrade) == "function"
        and type(brainSvc.getDecisionSummary) == "function"
    local brainDecision = (brainReady and safeCall(brainSvc.getDecisionSummary)) or nil

    local threatTieredReady = trainSvc ~= nil
        and type(trainSvc.classifyPlayerThreat) == "function"
        and type(trainSvc.getAliveInsuranceStatus) == "function"
    local aliveInsurance = (trainSvc and safeCall(trainSvc.getAliveInsuranceStatus)) or nil

    local pvpModesReady = false
    local okAb, abMod = pcall(require, "services/auto_best")
    if okAb and type(abMod) == "table" and type(abMod.computeBestPatch) == "function" then
        local okHh, hhPatch = pcall(abMod.computeBestPatch, "hero_hunter")
        local okPr, prPatch = pcall(abMod.computeBestPatch, "pvp_rampage")
        local okBa, baPatch = pcall(abMod.computeBestPatch, "best_afk")
        pvpModesReady = okHh and type(hhPatch) == "table"
            and hhPatch.rep_enabled == true
            and hhPatch.surv_prox_farm_enabled == false
            and hhPatch.surv_crowd_hop_enabled == false
            and okPr and type(prPatch) == "table"
            and prPatch.rep_enabled == true
            and prPatch.surv_prox_farm_enabled == false
            and prPatch.surv_crowd_hop_enabled == false
            and okBa and type(baPatch) == "table"
            and baPatch.rep_enabled == false
            and baPatch.tr_concurrent_ms_jf_allow_stationary == true
    end

    local perfStats = perfSvc and safeCall(perfSvc.getStats) or nil
    local sniperStats = combatSvc and safeCall(combatSvc.getSniperStats) or nil
    local passiveKiAndAdaptiveFpsReady = type(perfStats) == "table"
        and perfStats.adaptiveFpsMode ~= nil
        and type(sniperStats) == "table"
        and sniperStats.kiPassiveTicks ~= nil
        and gSvc ~= nil
        and type(gSvc.getUnownedShopCollectionItems) == "function"

    local trainYieldMemoryFixed = false
    if combatSvc ~= nil and type(combatSvc.hasAnySafeMobZone) == "function"
        and trainSvc ~= nil and type(trainSvc.computeServerCandidateScore) == "function"
    then
        local nowTs = os.time()
        local mockMap = {
            train_clean = {
                expiresAt = nowTs + 3600,
                mode = "train",
                durationSec = 900,
                shardsPerHr = 0,
                killsPerHr = 0,
                griefCount = 0,
                dodgeCount = 0,
                hopCount = 0,
            },
        }
        local sTrainClean = trainSvc.computeServerCandidateScore({ id = "train_clean", playing = 5, ping = 80 }, mockMap, nowTs)
        local sFresh = trainSvc.computeServerCandidateScore({ id = "fresh_srv", playing = 5, ping = 80 }, mockMap, nowTs)
        trainYieldMemoryFixed = isFiniteNumber(sTrainClean) and isFiniteNumber(sFresh) and (sTrainClean < sFresh)
    end

    return {
        empiricalCadenceReady = empiricalReady,
        empiricalCadence = empiricalSnap,
        grandmasterBrainReady = brainReady,
        brainDecision = brainDecision,
        threatTieredProxReady = threatTieredReady,
        aliveInsurance = aliveInsurance,
        pvpModesReady = pvpModesReady,
        passiveKiAndAdaptiveFpsReady = passiveKiAndAdaptiveFpsReady,
        trainYieldMemoryFixed = trainYieldMemoryFixed,
    }
end

local function collectV910Audit(svc, trainSvc)
    local killLogSvc = resolveService(svc, "KillLogService", "services/killlog_service")
    local repSvc = resolveService(svc, "RepService", "services/rep_service")
    local okBrain, brainSvc = pcall(require, "services/brain_service")

    local schemaVersion = tonumber(Config.get("config_schema_version")) or 0
    local schemaMigrated = (schemaVersion >= 910)

    local msJfPacing = (trainSvc and type(trainSvc.getConcurrentMsJfPacingInfo) == "function")
        and safeCall(trainSvc.getConcurrentMsJfPacingInfo)
        or nil
    local smartMsJfPacingReady = false
    if trainSvc ~= nil and type(trainSvc.computeConcurrentMsJfInterval) == "function" and type(msJfPacing) == "table" then
        local fastInt = safeCall(trainSvc.computeConcurrentMsJfInterval, "MS", true)
        local ecoInt = safeCall(trainSvc.computeConcurrentMsJfInterval, "MS", false)
        if isFiniteNumber(fastInt) and isFiniteNumber(ecoInt) then
            if Config.get("tr_ms_jf_smart_pacing") ~= false then
                smartMsJfPacingReady = (fastInt < 3.0) and (ecoInt >= 6.0)
            else
                smartMsJfPacingReady = true
            end
        end
    end

    local brainDecision = (okBrain and type(brainSvc) == "table" and type(brainSvc.getDecisionSummary) == "function")
        and safeCall(brainSvc.getDecisionSummary)
        or nil
    local superDominoReady = okBrain
        and type(brainSvc) == "table"
        and type(brainSvc.evaluateDominoSnipe) == "function"
        and type(brainSvc.getDecisionSummary) == "function"
        and Config.get("brain_super_domino_enabled") ~= nil
        and type(brainDecision) == "table"
        and brainDecision.superDomino ~= nil

    local nemesisGuard = (trainSvc and type(trainSvc.getNemesisGuardStatus) == "function")
        and safeCall(trainSvc.getNemesisGuardStatus)
        or nil
    local nemesisGuardReady = killLogSvc ~= nil
        and type(killLogSvc.isNemesis) == "function"
        and type(killLogSvc.getOnlineNemeses) == "function"
        and repSvc ~= nil
        and trainSvc ~= nil
        and type(trainSvc.evaluateNemesisRisk) == "function"
        and type(nemesisGuard) == "table"

    return {
        schemaVersion = schemaVersion,
        schemaMigrated = schemaMigrated,
        smartMsJfPacingReady = smartMsJfPacingReady,
        msJfPacing = msJfPacing,
        superDominoReady = superDominoReady,
        nemesisGuardReady = nemesisGuardReady,
        nemesisGuard = nemesisGuard,
    }
end

verifyState.collectV920Audit = function(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc)
    local repSvc = resolveService(svc, "RepService", "services/rep_service")
    local gSvc = gearSvc or resolveService(svc, "GearService", "services/gear_service")

    local schemaVersion = tonumber(Config.get("config_schema_version")) or 0
    local schemaMigrated = (schemaVersion >= 920)

    local pvpStats = (repSvc and type(repSvc.getPvpHunterStats) == "function")
        and safeCall(repSvc.getPvpHunterStats)
        or nil
    local pvpClassifierReady = (repSvc ~= nil)
        and type(repSvc.classifyPvpTarget) == "function"
        and type(repSvc.getPvpHunterStats) == "function"
        and type(repSvc.notifyThreatEvaded) == "function"
        and type(repSvc.isPlayerOnTankCache) == "function"
        and type(repSvc.recordTankPlayer) == "function"
        and type(pvpStats) == "table"
        and pvpStats.oneShotKills ~= nil
        and pvpStats.ghostEscapes ~= nil

    local pvpSynergyReady = false
    if dodgeSvc ~= nil
        and type(dodgeSvc.setRepThreatEvadedHandler) == "function"
        and gSvc ~= nil
        and type(gSvc.resolveSmartLoadoutContext) == "function"
        and type(gSvc.scoreItemForContext) == "function"
        and perfSvc ~= nil
    then
        local sDmg = safeCall(gSvc.scoreItemForContext, { Stat = { Damage = 100, MaxHealth = 500 } }, "PvP")
        local sPp = safeCall(gSvc.scoreItemForContext, { Stat = { PsychicPower = 1000 } }, "PvP")
        pvpSynergyReady = isFiniteNumber(sDmg) and isFiniteNumber(sPp) and sDmg > sPp
    end

    local sSweet, sCrammed, sSparse, sFull = nil, nil, nil, nil
    local highPopSweetSpotReady = false
    if trainSvc ~= nil and type(trainSvc.computeHighPopServerScore) == "function" then
        sSweet = safeCall(trainSvc.computeHighPopServerScore, { playing = 16, maxPlayers = 20, ping = 80 })
        sCrammed = safeCall(trainSvc.computeHighPopServerScore, { playing = 19, maxPlayers = 20, ping = 80 })
        sSparse = safeCall(trainSvc.computeHighPopServerScore, { playing = 6, maxPlayers = 20, ping = 80 })
        sFull = safeCall(trainSvc.computeHighPopServerScore, { playing = 20, maxPlayers = 20, ping = 80 })
        highPopSweetSpotReady = isFiniteNumber(sSweet)
            and isFiniteNumber(sCrammed)
            and isFiniteNumber(sSparse)
            and sSweet > sCrammed
            and sSweet > sSparse
            and sFull == -10000
    end

    local smartDetourReady = (Config.get("up_smart_detour_enabled") ~= nil)
        and (upgradeSvc ~= nil)
        and (type(upgradeSvc.evaluateMultiBuyCliff) == "function")

    return {
        schemaVersion = schemaVersion,
        schemaMigrated = schemaMigrated,
        pvpClassifierReady = pvpClassifierReady,
        pvpHunter = pvpStats,
        pvpSynergyReady = pvpSynergyReady,
        highPopSweetSpotReady = highPopSweetSpotReady,
        highPopScores = {
            sweet = sSweet,
            crammed = sCrammed,
            sparse = sSparse,
            full = sFull,
        },
        smartDetourReady = smartDetourReady,
    }
end

verifyState.collectV1000Audit = function(svc, trainSvc, _upgradeSvc, _dodgeSvc, _gearSvc, _perfSvc)
    local okHub, hubMod = pcall(require, "ui_hub")
    local instCount = 0
    if type(svc) == "table" and type(svc.getInstanceCount) == "function" then
        local okCnt, c = pcall(svc.getInstanceCount)
        instCount = (okCnt and tonumber(c)) or 0
    end
    local partialBd = (type(State.getMultiplierBreakdown) == "function") and safeCall(State.getMultiplierBreakdown, "FS") or nil
    local partialPayReady = (type(State.getMultiplierBreakdown) == "function")
        and (type(partialBd) == "table")
        and (Config.get("up_partial_pay_enabled") ~= nil)

    local guardianInfo = (type(State.getGuardianInfo) == "function") and safeCall(State.getGuardianInfo) or nil
    local guardianAp = (trainSvc and type(trainSvc.getGuardianAutopilotStatus) == "function") and safeCall(trainSvc.getGuardianAutopilotStatus) or nil
    local guardian3ArgFixed = (type(guardianInfo) == "table" and guardianInfo.activeLinkCount ~= nil)
        and (type(guardianAp) == "table" or type(State.getPlayerGuardian) == "function")

    local giftInfo = (type(State.getPendingTokenGiftInfo) == "function") and safeCall(State.getPendingTokenGiftInfo) or nil
    local tokenGiftKindReady = (type(State.getPendingTokenGiftInfo) == "function") and (type(giftInfo) == "table") and (giftInfo.amount ~= nil)

    local boardCounts = (type(State.getLeaderboardBoardCounts) == "function") and safeCall(State.getLeaderboardBoardCounts) or nil
    local f2pBoardParsed = (type(boardCounts) == "table")
        and (boardCounts.tp ~= nil)
        and (boardCounts.fs ~= nil)
        and (boardCounts.bt ~= nil)
        and (boardCounts.pp ~= nil)

    local okRep, repSvc = pcall(require, "services/rep_service")
    local pvpGhostStepReady = (type(Movement.tpTo) == "function")
        and (okRep and type(repSvc) == "table" and type(repSvc.getPvpHunterStats) == "function")

    local lazyBootKeyOk = (Config.get("ui_boot_collapsed") ~= nil)
    local hubReady = okHub and type(hubMod) == "table" and type(hubMod.create) == "function"
    local obsidianTurboReady = hubReady and lazyBootKeyOk
    local v101ApexHeroReady = (okRep and type(repSvc) == "table"
        and type(repSvc.getHeroGrindStats) == "function"
        and type(repSvc.setAutoPivotHandler) == "function")
        and (trainSvc and type(trainSvc.unequipDumbbellSoft) == "function"
        and type(trainSvc.getHighPopPoolSize) == "function")
        and ((tonumber(Config.get("config_schema_version")) or 0) >= 1002)

    local okQuest, questSvc = pcall(require, "services/quest_service")
    local v102MasterHardeningReady = (type(State.isUiHopHoldActive) == "function")
        and (type(State.getHeroRepBreakdown) == "function")
        and (type(State.setDeltaKeyRemainingHours) == "function")
        and (okQuest and type(questSvc) == "table" and type(questSvc.hasActionablePeriodicQuest) == "function")
        and (trainSvc and type(trainSvc.hasDeadlyApexInServer) == "function")
        and ((tonumber(Config.get("config_schema_version")) or 0) >= 1003)

    return {
        v1000PartialPayReady = partialPayReady,
        v1000Guardian3ArgFixed = guardian3ArgFixed,
        v1000TokenGiftKindReady = tokenGiftKindReady,
        v1000F2pBoardParsed = f2pBoardParsed,
        v1000PvpGhostStepReady = pvpGhostStepReady,
        v1000ObsidianTurboReady = obsidianTurboReady,
        v101ApexHeroReady = v101ApexHeroReady,
        v102MasterHardeningReady = v102MasterHardeningReady,
        footer = "SPTS - Genesis Hub",
        instanceCount = instCount,
    }
end

function VerifyV135.run(services)
    if verifyState.running then
        return false, "Verify v10.0.0 already running", nil
    end
    verifyState.running = true

    local okRun, okOut, summaryOut, reportOut = pcall(function()
        local svc = type(services) == "table" and services or {}
        local perfSvc = resolveService(svc, "PerfService", "services/perf_service")
        local combatSvc = resolveService(svc, "CombatService", "services/combat_service")
        local dodgeSvc = resolveService(svc, "DodgeService", "services/dodge_service")
        local trainSvc = resolveService(svc, "TrainService", "services/train_service")
        local radarSvc = resolveService(svc, "RadarService", "services/radar_service")
        local upgradeSvc = resolveService(svc, "UpgradeService", "services/upgrade_service")
        local questSvc = resolveService(svc, "QuestService", "services/quest_service")
        local gearSvc = resolveService(svc, "GearService", "services/gear_service")

        local uptimeSec = math.floor(math.max(0, os.clock() - (State.startedAt or os.clock())) * 10) / 10
        local elapsedMin = math.max(1 / 60, uptimeSec / 60)
        local remoteCount = tonumber(State.remoteCount) or 0
        local remotesPerMin = math.floor((remoteCount / elapsedMin) * 10) / 10

        local meta = {
            version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0",
            commit = (okBi and type(BuildInfo) == "table" and BuildInfo.commit) or "dev",
            placeVersion = tonumber(game.PlaceVersion) or 0,
            timestamp = os.date("%Y-%m-%d %H:%M:%S"),
            uptimeSec = uptimeSec,
            remotesPerMin = remotesPerMin,
            remoteCount = remoteCount,
            activeMode = tostring(State.activeMode or "Idle"),
            doing = tostring(State.doing or ""),
            currentZone = tostring(State.currentZone or ""),
        }

        local phase1 = collectPhase1(trainSvc, dodgeSvc)
        local phase2 = collectPhase2(perfSvc)
        local phase3 = collectPhase3(combatSvc, trainSvc, upgradeSvc)
        local phase4 = collectPhase4(radarSvc, upgradeSvc)
        local phase5 = collectPhase5(combatSvc)

        local stOk, stSummary, stReport = Watcher.runSelfTest(svc)
        local failedChecks = {}
        local bootUiErrorCount = 0
        if type(stReport) == "table" and type(stReport.checks) == "table" then
            for _, ch in ipairs(stReport.checks) do
                if ch.name == "Watcher.BootUiErrors" and type(ch.detail) == "table" then
                    bootUiErrorCount = tonumber(ch.detail.count) or 0
                end
                if ch.ok ~= true then
                    table.insert(failedChecks, {
                        name = ch.name,
                        detail = ch.detail,
                    })
                end
            end
        end

        local rtErrTotal = select(1, Watcher.getRuntimeErrorTotal())
        local lastDeathReport = nil
        if type(isfile) == "function" and type(readfile) == "function" then
            pcall(function()
                if isfile("GenesisHub/diagnostics/last_death.json") then
                    local raw = readfile("GenesisHub/diagnostics/last_death.json")
                    if type(raw) == "string" and #raw > 0 then
                        lastDeathReport = HttpService:JSONDecode(raw)
                    end
                end
            end)
        end

        local health = {
            passed = type(stReport) == "table" and (tonumber(stReport.passed) or 0) or (stOk and 1 or 0),
            failed = type(stReport) == "table" and (tonumber(stReport.failed) or 0) or (stOk and 0 or 1),
            failedChecks = failedChecks,
            selfTestSummary = tostring(stSummary or ""),
            runtimeErrors = tonumber(rtErrTotal) or 0,
            bootUiErrorCount = bootUiErrorCount,
            deaths = tonumber(State.deaths) or 0,
            griefDeaths = tonumber(State.griefDeaths) or 0,
            lastDeathReport = lastDeathReport,
        }

        local evSnap = safeCall(Registry.getLiveEventsSnapshot) or {}
        local allZones = safeCall(Registry.getMonsterZones) or {}
        local eventZones = {}
        for _, z in ipairs(allZones) do
            if type(z) == "table" and (z.isEventZone == true or (tonumber(z.id) or 0) >= 100) then
                table.insert(eventZones, {
                    id = tonumber(z.id) or 0,
                    name = tostring(z.name or ""),
                    isEventZone = z.isEventZone == true,
                    eventName = z.eventName,
                })
            end
        end
        local paidQuestsSkipped = {}
        for _, q in ipairs(evSnap.quests or {}) do
            if type(q) == "table" and q.isPaid == true and q.started ~= true and q.claimed ~= true then
                table.insert(paidQuestsSkipped, {
                    id = tostring(q.id or ""),
                    name = tostring(q.name or ""),
                    price = tonumber(q.price) or 0,
                    isPaid = true,
                    started = q.started == true,
                })
            end
        end
        local nextLocked = combatSvc and safeCall(combatSvc.getNextLockedZoneInfo) or nil
        local v137Audit = {
            boardCounts = safeCall(State.getLeaderboardBoardCounts) or { tp = 0, fs = 0, bt = 0, pp = 0 },
            nextLockedZone = nextLocked and { zoneId = nextLocked.zoneId, summary = nextLocked.summary } or nil,
            eventZones = eventZones,
            paidQuestsSkipped = paidQuestsSkipped,
            eventShopCount = type(evSnap.eventShop) == "table" and #evSnap.eventShop or 0,
            xmasPilot = combatSvc and safeCall(combatSvc.getChristmasEventPilotStatus) or nil,
        }

        local tcShopSnap = safeCall(State.getTimeCoinShopSnapshot)
        local packChanceOk = false
        pcall(function()
            local firstPack = (safeCall(Registry.getPacks) or {})[1]
            if firstPack and type(Registry.getPackShardWeight) == "function" then
                packChanceOk = tonumber(Registry.getPackShardWeight(firstPack.id)) ~= nil
            end
        end)
        local cdStrip = combatSvc and safeCall(combatSvc.getSkillCooldownStrip) or nil
        local sniperCatalog = combatSvc and safeCall(combatSvc.getSniperCatalog) or nil
        local sniperReapBlocked = true
        if type(sniperCatalog) == "table" and type(sniperCatalog.zones) == "table" then
            for _, zRow in ipairs(sniperCatalog.zones) do
                if type(zRow) == "table" and zRow.eligible ~= true then
                    local skName = tostring(zRow.skill or zRow.skillId or "")
                    if string.find(skName, "Reap", 1, true) ~= nil or skName == "FrostWraithSkill" then
                        sniperReapBlocked = false
                        break
                    end
                end
            end
        else
            sniperReapBlocked = false
        end
        local v800Audit = {
            rejoinHookActive = State.rejoinHookActive == true,
            strictStealth = Config.get("surv_strict_stealth") == true,
            adminAction = tostring(Config.get("surv_admin_action") or "Pause & Alert"),
            sniperReapBlocked = sniperReapBlocked,
            packChanceWeightsLoaded = packChanceOk,
            timeCoinShopLoaded = type(tcShopSnap) == "table" and tcShopSnap.loaded == true,
            skillCdStripReady = type(cdStrip) == "table",
            uiSyncClean = (tonumber(rtErrTotal) or 0) == 0,
        }

        local dailyList = (questSvc and type(questSvc.getDailyQuestTargets) == "function") and safeCall(questSvc.getDailyQuestTargets) or nil
        local dailyElig, dailySkip = 0, 0
        if type(dailyList) == "table" then
            for _, row in ipairs(dailyList) do
                if type(row) == "table" then
                    if row.eligible == true then
                        dailyElig = dailyElig + 1
                    elseif row.infeasible == true then
                        dailySkip = dailySkip + 1
                    end
                end
            end
        end
        local v138Audit = {
            skillTops = safeCall(Registry.getSkillTops),
            steadyTokenBurstCap = safeCall(State.getSteadyTokenBurstCap) or 0,
            rankTokenPerMin = safeCall(State.getRankTokenPerMin),
            nextRankReqs = safeCall(State.getNextRankReqs),
            periodicFilter = safeCall(questSvc and questSvc.getPeriodicFilterSummary),
            repBonus = safeCall(State.getReputationBonusInfo),
            dailyTargets = tostring(dailyElig) .. " / " .. tostring(dailySkip),
            dailyEligible = dailyElig,
            dailySkipped = dailySkip,
            weekendX2Status = safeCall(Registry.detectWeekendStatsStatus),
            estimatedColdRates = {
                FS = safeCall(Registry.estimateStatRatePerSec, "FS"),
                BT = safeCall(Registry.estimateStatRatePerSec, "BT"),
                PP = safeCall(Registry.estimateStatRatePerSec, "PP"),
            },
        }

        local universalAlive = (svc.universalAlive == true)
        if svc.universalAlive == nil and type(stReport) == "table" and type(stReport.checks) == "table" then
            for _, ch in ipairs(stReport.checks) do
                if ch.name == "UI.UniversalAlive" then
                    universalAlive = (ch.ok == true)
                end
            end
        end
        local v810Audit = {
            universalAlive = universalAlive,
            antiBan = safeCall(State.getAntiBanTelemetry),
            v138Live = {
                rankTokensPerMin = safeCall(State.getRankTokenPerMin),
                pendingTokenGift = safeCall(State.getPendingTokenGift),
                guardian = safeCall(State.getGuardianInfo),
                powerSense = safeCall(State.getPowerSenseInfo),
            },
            travelMode = tostring(Config.get("surv_travel_mode") or "Instant (Fast)"),
            expertMode = Config.get("ui_expert_mode") == true,
            kpiGridReady = svc.kpiGridReady == true,
            blitzSniperWeave = Config.get("cb_blitz_sniper_weave") == true,
            safeOnlyBlitzVerified = (Config.get("cb_blitz_sniper_weave") ~= true),
        }

        local v139Audit = {
            boardCounts = safeCall(State.getLeaderboardBoardCounts) or { tp = 0, fs = 0, bt = 0, pp = 0 },
            localLbTag = safeCall(State.getPlayerLeaderboardTag, Players.LocalPlayer),
            serverLbTagSummary = safeCall(State.getLeaderboardTagSummary),
            btChainsCount = #(safeCall(Registry.getBodyChains) or {}),
            monsterBeamGuardActive = true,
        }

        local v820Audit = {
            compactMiniHudReady = true,
            huntIndexSafeOnly = Config.get("cb_hunt_index_safe_only") ~= false,
            autoFinishSafeIndex = Config.get("cb_auto_finish_safe_index") == true,
            heroOppEnabled = Config.get("rep_hero_opportunist") == true,
            skillLvlCachePath = "GenesisHub/cache/skill_lvl_caps.json",
        }

        local lpV850 = Players.LocalPlayer
        local bpV850 = lpV850 and lpV850:FindFirstChildOfClass("Backpack")
        local charV850 = State.getCharacter()
        local sleighOwned = (charV850 and charV850:FindFirstChild("CometSleigh") ~= nil)
            or (bpV850 and bpV850:FindFirstChild("CometSleigh") ~= nil)
            or false
        local rsV850 = game:GetService("ReplicatedStorage")
        local santaFolder = rsV850:FindFirstChild("SantaSleigh")
        local santaCfg = santaFolder and santaFolder:FindFirstChild("Config")
        local trophyToolFound = false
        for _, container in ipairs({ charV850, bpV850 }) do
            if container then
                for _, child in ipairs(container:GetChildren()) do
                    if child:IsA("Tool") and child:GetAttribute("LegacyTier") ~= nil then
                        trophyToolFound = true
                        break
                    end
                end
            end
        end
        local v850Audit = {
            sleighOwned = sleighOwned,
            sleighConfigFound = santaCfg ~= nil,
            sleighStateEventFound = (santaFolder and santaFolder:FindFirstChild("StateEvent") ~= nil) or false,
            guardianAutopilot = (type(trainSvc) == "table" and type(trainSvc.getGuardianAutopilotStatus) == "function") and trainSvc.getGuardianAutopilotStatus() or nil,
            timeCoinOffers = (type(State.getTimeCoinOfferSummary) == "function") and State.getTimeCoinOfferSummary() or nil,
            legacyTrophy = {
                eventFound = rsV850:FindFirstChild("LegacyTrophyEvent") ~= nil,
                toolFound = trophyToolFound,
                verifiedPayload = "Raise",
            },
        }
        local okAb, abMod = pcall(require, "services/auto_best")
        local okPatch, autoOptimalPatch = false, nil
        if okAb and type(abMod) == "table" and type(abMod.computeBestPatch) == "function" then
            okPatch, autoOptimalPatch = pcall(abMod.computeBestPatch, "best_afk")
        end
        local v860Audit = {
            autoBestLoaded = okAb and type(abMod) == "table" and type(abMod.apply) == "function",
            autoOptimalOk = okPatch and type(autoOptimalPatch) == "table"
                and autoOptimalPatch.cb_enabled == false
                and autoOptimalPatch.q_periodic_eta_filter == false
                and autoOptimalPatch.tr_fallback_stat == "BT"
                and autoOptimalPatch.surv_travel_mode == "Instant (Fast)"
                and autoOptimalPatch.surv_ghost_comet_sleigh == false,
            autoBestProfile = "best_afk",
            lagCatchupExported = type(trainSvc) == "table" and type(trainSvc.getActiveLagCatchup) == "function",
            lagCatchupActive = (type(trainSvc) == "table" and type(trainSvc.getActiveLagCatchup) == "function") and trainSvc.getActiveLagCatchup() or nil,
            remoteCmdBridgeExported = type(Watcher.pollRemoteCommand) == "function",
            remoteCmdBridgeEnabled = Config.get("remote_cmd_bridge_enabled") == true,
            travelMode = tostring(Config.get("surv_travel_mode") or "Instant (Fast)"),
            fallbackStat = tostring(Config.get("tr_fallback_stat") or "BT"),
        }
        local report = {
            meta = meta,
            phase1 = phase1,
            phase2 = phase2,
            phase3 = phase3,
            phase4 = phase4,
            phase5 = phase5,
            v720 = collectV720Audit(phase1, phase3, phase4, combatSvc, meta),
            v730 = collectV730Audit(phase3, phase4, combatSvc, upgradeSvc, meta),
            v740 = collectV740Audit(phase3, phase4, combatSvc, upgradeSvc, meta),
            v750 = collectV750Audit(phase3, phase4, combatSvc, upgradeSvc, meta),
            v760 = collectV760Audit(phase3, phase4, combatSvc, meta, health),
            v770 = collectV770Audit(phase3, combatSvc, meta, health),
            v780 = collectV780Audit(phase3, combatSvc, trainSvc, dodgeSvc, meta, health),
            v790 = collectV790Audit(phase3, combatSvc, trainSvc, dodgeSvc, meta, health, upgradeSvc, questSvc),
            v800 = v800Audit,
            v810 = v810Audit,
            v820 = v820Audit,
            v850 = v850Audit,
            v860 = v860Audit,
            v870 = collectV870Audit(svc, questSvc),
            v880 = collectV880Audit(svc, upgradeSvc, questSvc),
            v890 = collectV890Audit(trainSvc),
            v900 = collectV900Audit(svc, trainSvc, combatSvc, perfSvc, gearSvc),
            v910 = collectV910Audit(svc, trainSvc),
            v920 = verifyState.collectV920Audit(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc),
            v1000 = verifyState.collectV1000Audit(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc),
            v137 = v137Audit,
            v138 = v138Audit,
            v139 = v139Audit,
            health = health,
        }

        local summaryChecks, passed, failed = buildSummaryChecks(report)
        report.summaryChecks = summaryChecks
        report.passed = passed
        report.failed = failed

        local savedPath = nil
        if type(writefile) == "function" then
            ensureDirs()
            local okEnc, json = pcall(function()
                return HttpService:JSONEncode(report)
            end)
            if okEnc and type(json) == "string" then
                local okWrite = pcall(writefile, VERIFY_PATH, json)
                if okWrite then
                    savedPath = VERIFY_PATH
                end
            end
        end

        local summary = string.format(
            "Verify v10.0.0: %d/%d passed (%d failed)%s",
            passed,
            passed + failed,
            failed,
            savedPath and (" -> " .. savedPath) or ""
        )
        Watcher.recordAction("VERIFY_V1000", summary)
        return failed == 0, summary, report
    end)

    verifyState.running = false
    if not okRun then
        local errMsg = "Verify v10.0.0 error: " .. tostring(okOut)
        Watcher.recordAction("VERIFY_V1000_ERR", errMsg)
        return false, errMsg, nil
    end
    return okOut, summaryOut, reportOut
end

return VerifyV135
