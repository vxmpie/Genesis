-- --- Services ---
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

-- --- Modules ---
local Config = require("config")
local State = require("state")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer

local IGNORED_COSMETIC_VFX = {
    LaserBeam = true,
    DashAfterimage = true,
    SwordModel = true,
    EffectEmit = true,
}

-- --- Module ---
local DodgeProjectiles = {}

local ctx = nil
local trackedProjectiles = {}
local heartbeatConn = nil
local MAX_TRACKED_PROJECTILES = 48

-- --- Context ---
function DodgeProjectiles.bind(subCtx)
    ctx = subCtx
end

-- --- Helpers ---
function DodgeProjectiles.isMonsterBeamVfx(obj, part)
    local rbs = ctx.remoteBindState
    local objName = obj and tostring(obj.Name or "") or ""
    local partName = part and tostring(part.Name or "") or ""
    local objLow = string.lower(objName)
    local partLow = string.lower(partName)
    if string.find(objLow, "monsterbeam", 1, true) ~= nil
        or string.find(partLow, "monsterbeam", 1, true) ~= nil
    then
        return true, rbs.lastNpcBeamNpc
    end
    if objName == "LaserBeam" or partName == "LaserBeam" then
        local recentNpcBeam = (os.clock() - (tonumber(rbs.lastNpcBeamAt) or 0)) <= 2.0
        local nearMob, nearMobModel = false, nil
        if not recentNpcBeam then
            local beamPos = (part and part.Position) or (obj and ctx.getInstancePos(obj)) or nil
            if typeof(beamPos) == "Vector3" and type(ctx.isNearLiveMob) == "function" then
                local isNear, _, mobModel = ctx.isNearLiveMob(beamPos, 30)
                nearMob = isNear == true
                nearMobModel = mobModel
            end
        end
        if recentNpcBeam or nearMob then
            return true, nearMobModel or rbs.lastNpcBeamNpc
        end
        return false, nil
    end
    local isLookObj = (objName == "Look") or (partName == "Look")
    if not isLookObj and obj and obj.Parent and obj.Parent.Name == "SkillLooks" then
        isLookObj = true
    end
    if not isLookObj then
        return false, nil
    end
    if (os.clock() - (tonumber(rbs.lastNpcBeamAt) or 0)) > 0.60 then
        return false, nil
    end
    local startPos = rbs.lastNpcBeamStartPos
    local vfxPos = (part and part.Position) or (obj and ctx.getInstancePos(obj)) or nil
    if typeof(startPos) == "Vector3" and typeof(vfxPos) == "Vector3" then
        local delta = vfxPos - startPos
        local distStart = delta.Magnitude
        if distStart <= 45 then
            return true, rbs.lastNpcBeamNpc
        end
        local dir = rbs.lastNpcBeamDir
        if typeof(dir) == "Vector3" and dir.Magnitude > 0.01 then
            local proj = delta:Dot(dir)
            if proj >= -10 and proj <= 350 then
                local closest = startPos + dir * math.max(0, proj)
                if (vfxPos - closest).Magnitude <= 24 then
                    return true, rbs.lastNpcBeamNpc
                end
            end
        end
        return false, nil
    end
    return true, rbs.lastNpcBeamNpc
end

-- --- Projectile Heartbeat ---
local function stepProjectiles(dt)
    pcall(function()
        local now = os.clock()
        local myHrp = State.getHRP()
        local rbs = ctx.remoteBindState
        for i = #trackedProjectiles, 1, -1 do
            local entry = trackedProjectiles[i]
            if not entry.obj.Parent or not entry.part.Parent or (now - entry.bornAt) > 3.0 or entry.triggered then
                table.remove(trackedProjectiles, i)
            elseif myHrp then
                local pos = entry.part.Position
                local vel = ctx.readPartVelocity(entry.obj, entry.part, entry.prevPos, dt, entry.bv, entry.lv)
                entry.prevPos = pos
                local speed = vel.Magnitude
                local toMe = myHrp.Position - pos
                local dist = toMe.Magnitude
                if dist > 0.01 and speed >= 8 then
                    local dir = vel.Unit
                    local dot = dir:Dot(toMe.Unit)
                    if dot > 0.60 then
                        local projDist = toMe:Dot(dir)
                        local eta = projDist / speed
                        local closestPt = pos + dir * projDist
                        local cpa = (myHrp.Position - closestPt).Magnitude
                        local sz = entry.part.Size
                        local radius = math.max(sz.X, sz.Y, sz.Z) * 0.5
                        local cpaMargin = entry.fromMob and 12 or 32
                        if eta >= 0 and eta <= 1.2 and cpa <= (radius + cpaMargin) then
                            entry.triggered = true
                            if entry.fromMob then
                                if not (entry.mobModel and ctx.isZeroDamageMob(entry.mobModel)) then
                                    rbs.lastMobName = entry.mobModel and tostring(entry.mobModel.Name) or "ProjectileMob"
                                    ctx.triggerMobMicroBlink(pos, "MobProjectile", false)
                                end
                            elseif Config.get("surv_ui_dodge") == true or Config.get("surv_auto_counter") == true then
                                local attacker = ctx.resolveProjectileAttacker(pos, dir)
                                ctx.tryCounterOrDodgePlayer(attacker, entry.part, "Projectile", sz.Magnitude)
                            end
                        end
                    end
                end
                if (not entry.triggered) and (not entry.fromMob) and (now - entry.bornAt) <= 1.5 then
                    local sz = entry.part.Size
                    local radius = math.max(sz.X, sz.Y, sz.Z) * 0.5
                    local expanding = sz.Magnitude > ((entry.initSizeMag or 0) + 1.5)
                    if dist <= math.max(radius + 28, 42)
                        and (expanding or dist <= 24)
                        and ctx.hasNearbyNonAllyPlayer(pos, 650, true)
                    then
                        if Config.get("surv_ui_dodge") == true or Config.get("surv_auto_counter") == true then
                            entry.triggered = true
                            local attacker = ctx.resolveProjectileAttacker(pos, nil)
                            ctx.tryCounterOrDodgePlayer(attacker, entry.part, "ExplosionAoE", sz.Magnitude)
                        end
                    end
                end
            end
        end
    end)

    if #trackedProjectiles == 0 and heartbeatConn then
        heartbeatConn:Disconnect()
        heartbeatConn = nil
    end
end

local function ensureHeartbeat()
    if heartbeatConn then
        return
    end
    heartbeatConn = RunService.Heartbeat:Connect(stepProjectiles)
end

local function pushTrackedProjectile(entry)
    while #trackedProjectiles >= MAX_TRACKED_PROJECTILES do
        table.remove(trackedProjectiles, 1)
    end
    table.insert(trackedProjectiles, entry)
    ensureHeartbeat()
end

local function watchDeferredPart(container, onPart)
    if (not container) or (not container.Parent) or not (container:IsA("Model") or container:IsA("Folder")) then
        return
    end
    local fired = false
    local conn = nil
    conn = container.ChildAdded:Connect(function(child)
        if fired then
            return
        end
        local found = child:IsA("BasePart") and child or child:FindFirstChildWhichIsA("BasePart", true)
        if found then
            fired = true
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
                conn = nil
            end
            onPart(found)
        end
    end)
    task.delay(0.35, function()
        if conn then
            pcall(function()
                conn:Disconnect()
            end)
            conn = nil
        end
    end)
end

-- --- Folder Hooks ---
function DodgeProjectiles.hookNutcrackerFolder(folder)
    local rbs = ctx.remoteBindState
    if rbs.nutcrackerConn then
        pcall(function()
            rbs.nutcrackerConn:Disconnect()
        end)
        rbs.nutcrackerConn = nil
    end
    if not folder then
        return
    end
    local function processNutcrackerPart(obj, part)
        local myHrp = State.getHRP()
        if not myHrp or not part or not part.Parent then
            return
        end
        local now = os.clock()
        local distToMe = (part.Position - myHrp.Position).Magnitude
        local cachedBv = part:FindFirstChildOfClass("BodyVelocity") or obj:FindFirstChildOfClass("BodyVelocity") or false
        local cachedLv = part:FindFirstChildOfClass("LinearVelocity") or obj:FindFirstChildOfClass("LinearVelocity") or false
        local vel = ctx.readPartVelocity(obj, part, nil, 0, cachedBv, cachedLv)
        local toMe = myHrp.Position - part.Position
        local movingAway = vel.Magnitude >= 8 and toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) < -0.2
        local approachingMe = vel.Magnitude >= 8 and toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) > 0.2
        local hasDangerNearby = rbs.hasNearbyDangerousPlayer(part.Position, 650, true)
        local closerEnemy = ctx.resolveProjectileAttacker(part.Position, nil)
        local enemyCloserThanMe = false
        if closerEnemy and closerEnemy ~= LocalPlayer and closerEnemy.Character then
            local eHrp = closerEnemy.Character:FindFirstChild("HumanoidRootPart")
            if eHrp and (eHrp.Position - part.Position).Magnitude < distToMe then
                enemyCloserThanMe = true
            end
        end
        if (not enemyCloserThanMe) and rbs.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, true) then
            return
        end
        if not hasDangerNearby and (not enemyCloserThanMe) then
            if (now - rbs.getLastLocalSkillCastAt()) <= 1.5
                and (ctx.isCombatAutomationActive()
                    or distToMe <= 24
                    or select(1, ctx.isNearLiveMob(part.Position, 55))
                    or movingAway
                    or rbs.isSelfSkillEffectName(obj.Name)
                    or rbs.isSelfSkillEffectName(part.Name))
            then
                return
            end
        end
        if distToMe <= 24 and hasDangerNearby then
            local attacker = closerEnemy or ctx.resolveProjectileAttacker(part.Position, nil)
            if attacker == LocalPlayer then
                return
            end
            if (attacker ~= nil and attacker ~= LocalPlayer) or approachingMe then
                ctx.tryCounterOrDodgePlayer(attacker, part, "Nutcracker:FX", part.Size.Magnitude)
                return
            end
        end
        pushTrackedProjectile({
            obj = obj,
            part = part,
            bv = cachedBv,
            lv = cachedLv,
            prevPos = part.Position,
            initSizeMag = part.Size.Magnitude,
            bornAt = now,
            fromMob = false,
            mobPos = nil,
            mobModel = nil,
            triggered = false,
        })
    end
    local okConn, conn = pcall(function()
        return folder.ChildAdded:Connect(function(obj)
            if Config.get("surv_ui_dodge") ~= true and Config.get("surv_auto_counter") ~= true then
                return
            end
            local myHrp = State.getHRP()
            if not myHrp then
                return
            end
            local part = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart", true)
            if not part then
                watchDeferredPart(obj, function(latePart)
                    processNutcrackerPart(obj, latePart)
                end)
                return
            end
            processNutcrackerPart(obj, part)
        end)
    end)
    if okConn and conn then
        rbs.nutcrackerConn = conn
    end
end

function DodgeProjectiles.pruneSkillLooksConns()
    local rbs = ctx.remoteBindState
    for f, entry in pairs(rbs.skillLooksConns) do
        if (not f) or (not f.Parent) then
            if type(entry) == "table" then
                if entry.childConn then
                    pcall(function()
                        entry.childConn:Disconnect()
                    end)
                end
                if entry.ancestryConn then
                    pcall(function()
                        entry.ancestryConn:Disconnect()
                    end)
                end
            elseif entry then
                pcall(function()
                    entry:Disconnect()
                end)
            end
            rbs.skillLooksConns[f] = nil
        end
    end
end

function DodgeProjectiles.hookSkillLooksFolder(folder)
    if not folder or not folder:IsA("Folder") then
        return
    end
    local rbs = ctx.remoteBindState
    DodgeProjectiles.pruneSkillLooksConns()
    if rbs.skillLooksConns[folder] then
        return
    end
    local childConn = folder.ChildAdded:Connect(function(sub)
        if not sub or not sub.Parent then
            return
        end
        local subPart = sub:IsA("BasePart") and sub or sub:FindFirstChildWhichIsA("BasePart", true)
        local isBeam, beamMob = DodgeProjectiles.isMonsterBeamVfx(sub, subPart)
        if isBeam then
            if beamMob and ctx.isZeroDamageMob(beamMob) then
                return
            end
            if subPart then
                pushTrackedProjectile({
                    obj = sub,
                    part = subPart,
                    bv = false,
                    lv = false,
                    prevPos = subPart.Position,
                    initSizeMag = subPart.Size.Magnitude,
                    bornAt = os.clock(),
                    fromMob = true,
                    mobPos = beamMob and ctx.getInstancePos(beamMob) or nil,
                    mobModel = beamMob,
                    triggered = false,
                })
            end
        end
    end)
    local ancestryConn = nil
    local function cleanupFolderConn()
        if childConn then
            pcall(function()
                childConn:Disconnect()
            end)
            childConn = nil
        end
        if ancestryConn then
            pcall(function()
                ancestryConn:Disconnect()
            end)
            ancestryConn = nil
        end
        rbs.skillLooksConns[folder] = nil
    end
    ancestryConn = folder.AncestryChanged:Connect(function(_, parent)
        if parent == nil or folder.Parent == nil then
            cleanupFolderConn()
        end
    end)
    rbs.skillLooksConns[folder] = {
        childConn = childConn,
        ancestryConn = ancestryConn,
    }
end

function DodgeProjectiles.hookEffectsFolder(effects)
    local rbs = ctx.remoteBindState
    local existingSkillLooks = effects:FindFirstChild("SkillLooks")
    if existingSkillLooks then
        DodgeProjectiles.hookSkillLooksFolder(existingSkillLooks)
    end
    local function processEffectPart(obj, part, expInst)
        local myHrp = State.getHRP()
        if not myHrp or not part or not part.Parent then
            return
        end
        local distToMe = (part.Position - myHrp.Position).Magnitude
        local now = os.clock()
        local isMobBeamVfx, beamMobModel = DodgeProjectiles.isMonsterBeamVfx(obj, part)
        if isMobBeamVfx then
            local nearBeamMob, nearBeamMobPos, nearBeamMobModel = ctx.isNearLiveMob(part.Position, 24)
            local ownerMob = beamMobModel or nearBeamMobModel
            if ownerMob and ctx.isZeroDamageMob(ownerMob) then
                return
            end
            pushTrackedProjectile({
                obj = obj,
                part = part,
                bv = false,
                lv = false,
                prevPos = part.Position,
                initSizeMag = part.Size.Magnitude,
                bornAt = now,
                fromMob = true,
                mobPos = nearBeamMob and nearBeamMobPos or (ownerMob and ctx.getInstancePos(ownerMob) or nil),
                mobModel = ownerMob,
                triggered = false,
            })
            return
        end
        if IGNORED_COSMETIC_VFX[obj.Name] then
            return
        end
        local cachedBv = part:FindFirstChildOfClass("BodyVelocity") or obj:FindFirstChildOfClass("BodyVelocity") or false
        local cachedLv = part:FindFirstChildOfClass("LinearVelocity") or obj:FindFirstChildOfClass("LinearVelocity") or false
        local vel = ctx.readPartVelocity(obj, part, nil, 0, cachedBv, cachedLv)
        local toMe = myHrp.Position - part.Position
        local hasDangerNearby = rbs.hasNearbyDangerousPlayer(part.Position, 650, true)
        local movingAwayFromMe = vel.Magnitude >= 8
            and toMe.Magnitude > 0.01
            and vel.Unit:Dot(toMe.Unit) < -0.2
        local closerEnemy = ctx.resolveProjectileAttacker(part.Position, nil)
        local enemyCloserThanMe = false
        if closerEnemy and closerEnemy ~= LocalPlayer and closerEnemy.Character then
            local eHrp = closerEnemy.Character:FindFirstChild("HumanoidRootPart")
            if eHrp and (eHrp.Position - part.Position).Magnitude < distToMe then
                enemyCloserThanMe = true
            end
        end
        if (not enemyCloserThanMe) and rbs.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, false) then
            return
        end
        if (not hasDangerNearby) and (not enemyCloserThanMe) then
            if (now - rbs.getLastLocalSkillCastAt()) <= 1.5
                and (ctx.isCombatAutomationActive()
                    or distToMe <= 24
                    or select(1, ctx.isNearLiveMob(part.Position, 55))
                    or movingAwayFromMe
                    or rbs.isSelfSkillEffectName(obj.Name)
                    or rbs.isSelfSkillEffectName(part.Name))
            then
                return
            end
        end
        if (not hasDangerNearby) and (not enemyCloserThanMe) and distToMe <= 12 and vel.Magnitude >= 8 then
            if toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) <= 0.1 then
                return
            end
        end
        local fromMob, mobPos, mobModel = ctx.isNearLiveMob(part.Position, 18)
        local isBlastPart = (expInst ~= nil) or ctx.isBlastEffectName(obj.Name) or ctx.isBlastEffectName(part.Name)
        if isBlastPart
            and distToMe <= 48
            and (not fromMob)
            and hasDangerNearby
        then
            local attacker = closerEnemy or ctx.resolveProjectileAttacker(part.Position, nil)
            ctx.tryCounterOrDodgePlayer(attacker, part, "ExplosionAoE", part.Size.Magnitude)
            return
        end
        pushTrackedProjectile({
            obj = obj,
            part = part,
            bv = cachedBv,
            lv = cachedLv,
            prevPos = part.Position,
            initSizeMag = part.Size.Magnitude,
            bornAt = now,
            fromMob = fromMob,
            mobPos = mobPos,
            mobModel = mobModel,
            triggered = false,
        })
    end
    table.insert(ctx.connections, effects.ChildAdded:Connect(function(obj)
        if Config.get("cb_mob_auto_dodge") ~= true
            and Config.get("surv_ui_dodge") ~= true
            and Config.get("surv_auto_counter") ~= true
        then
            return
        end
        if string.sub(obj.Name, 1, 14) == "SoulAttackBeam" then
            ctx.handleSoulAttackBeam(obj)
            return
        end
        if obj.Name == "SkillLooks" and obj:IsA("Folder") then
            DodgeProjectiles.hookSkillLooksFolder(obj)
            return
        end
        local myHrp = State.getHRP()
        if not myHrp then
            return
        end
        local expInst = obj:IsA("Explosion") and obj or obj:FindFirstChildWhichIsA("Explosion", true)
        local part = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart", true)
        if not part then
            if expInst then
                local expPos = expInst.Position
                if (expPos - myHrp.Position).Magnitude <= 48
                    and not select(1, ctx.isNearLiveMob(expPos, 18))
                    and rbs.hasNearbyDangerousPlayer(expPos, 650, true)
                then
                    ctx.tryCounterOrDodgePlayer(ctx.resolveProjectileAttacker(expPos, nil), nil, "ExplosionAoE", tonumber(expInst.BlastRadius) or 0)
                end
            else
                watchDeferredPart(obj, function(latePart)
                    processEffectPart(obj, latePart, expInst)
                end)
            end
            return
        end
        processEffectPart(obj, part, expInst)
    end))
end

-- --- Lifecycle ---
function DodgeProjectiles.destroy()
    if heartbeatConn then
        pcall(function()
            heartbeatConn:Disconnect()
        end)
        heartbeatConn = nil
    end
    local rbs = ctx and ctx.remoteBindState
    if rbs then
        if rbs.nutcrackerConn then
            pcall(function()
                rbs.nutcrackerConn:Disconnect()
            end)
            rbs.nutcrackerConn = nil
        end
        for f, entry in pairs(rbs.skillLooksConns) do
            if type(entry) == "table" then
                if entry.childConn then
                    pcall(function()
                        entry.childConn:Disconnect()
                    end)
                end
                if entry.ancestryConn then
                    pcall(function()
                        entry.ancestryConn:Disconnect()
                    end)
                end
            elseif entry then
                pcall(function()
                    entry:Disconnect()
                end)
            end
            rbs.skillLooksConns[f] = nil
        end
        rbs.skillLooksConns = {}
    end
    trackedProjectiles = {}
end

return DodgeProjectiles
