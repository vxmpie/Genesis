-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local WebhookService = {}

local LocalPlayer = Players.LocalPlayer
local lastSummaryAt = os.clock()
local lastRank = nil

-- --- HTTP Helper ---
local function getRequestFn()
    return request or http_request or (syn and syn.request) or (fluxus and fluxus.request)
end

local function postPayload(url, bodyTbl)
    if type(url) ~= "string" or #url < 15 then
        return false, "Invalid webhook URL"
    end
    local reqFn = getRequestFn()
    if type(reqFn) ~= "function" then
        return false, "HTTP request function unavailable"
    end
    local okEnc, json = pcall(function()
        return HttpService:JSONEncode(bodyTbl)
    end)
    if not okEnc then
        return false, "JSONEncode failed"
    end
    task.spawn(function()
        pcall(function()
            reqFn({
                Url = url,
                Method = "POST",
                Headers = { ["Content-Type"] = "application/json" },
                Body = json,
            })
        end)
    end)
    return true
end

-- --- Embed Builders ---
function WebhookService.sendSummaryNow(fps)
    local url = tostring(Config.get("wh_url") or "")
    if #url < 15 then
        return false, "Webhook URL not set"
    end
    local stats = State.getAllStats()
    local rates = State.getSessionRates()
    local playerName = LocalPlayer and LocalPlayer.Name or "Unknown"

    local embed = {
        title = "Genesis Hub - SPTS Session Summary",
        color = 15048717,
        fields = {
            {
                name = "Player & Rank",
                value = string.format("%s | Rank: %s | MQ #%d", playerName, tostring(stats.Rank), stats.MainQuestNo),
                inline = false,
            },
            {
                name = "Stats (Current / Per Hour)",
                value = string.format(
                    "FS: %s (+%s/hr)\nBT: %s (+%s/hr)\nPP: %s (+%s/hr)\nMS: %s (+%s/hr)\nJF: %s (+%s/hr)",
                    State.formatNumber(stats.FS), State.formatNumber(rates.FS),
                    State.formatNumber(stats.BT), State.formatNumber(rates.BT),
                    State.formatNumber(stats.PP), State.formatNumber(rates.PP),
                    State.formatNumber(stats.MS), State.formatNumber(rates.MS),
                    State.formatNumber(stats.JF), State.formatNumber(rates.JF)
                ),
                inline = false,
            },
            {
                name = "Economy & Combat",
                value = string.format(
                    "Tokens: %s (+%s/hr) | Shards: %s (+%s/hr)\nKills: %d | Deaths: %d | FPS: %d",
                    State.formatNumber(stats.Tokens), State.formatNumber(rates.Tokens),
                    State.formatNumber(stats.Shards), State.formatNumber(rates.Shards),
                    State.mobKills, State.deaths, tonumber(fps) or 0
                ),
                inline = false,
            },
        },
        footer = {
            text = "Genesis Hub SPTS - " .. os.date("%Y-%m-%d %H:%M:%S"),
        },
    }

    lastSummaryAt = os.clock()
    Watcher.recordAction("WEBHOOK", "Sent SPTS summary embed")
    return postPayload(url, { embeds = { embed } })
end

function WebhookService.sendTest()
    local url = tostring(Config.get("wh_url") or "")
    if #url < 15 then
        return false, "Webhook URL not set"
    end
    local embed = {
        title = "Genesis Hub - SPTS Webhook Test",
        description = "Webhook connection verified successfully.",
        color = 5025616,
        footer = { text = os.date("%Y-%m-%d %H:%M:%S") },
    }
    return postPayload(url, { embeds = { embed } })
end

function WebhookService.notifyRareEvent(title, detail, bypassRareToggle)
    if Config.get("wh_enabled") ~= true then
        return
    end
    if not bypassRareToggle and Config.get("wh_rare_drop") ~= true then
        return
    end
    local url = tostring(Config.get("wh_url") or "")
    if #url < 15 then
        return
    end
    local embed = {
        title = tostring(title or "SPTS Alert"),
        description = tostring(detail or ""),
        color = 12616956,
        footer = { text = os.date("%Y-%m-%d %H:%M:%S") },
    }
    postPayload(url, { embeds = { embed } })
end

-- --- Auto Step ---
function WebhookService.stepSummary(fps)
    local curRank = State.getStat("Rank")
    if lastRank ~= nil and curRank ~= lastRank and curRank ~= "Unknown" then
        if Config.get("wh_rare_drop") == true or Config.get("wh_milestone_alert_enabled") == true then
            WebhookService.notifyRareEvent("SPTS Rank Up", string.format("Rank changed: %s -> %s", tostring(lastRank), tostring(curRank)), true)
        end
    end
    lastRank = curRank

    if Config.get("wh_enabled") ~= true then
        return
    end
    local intervalSec = math.max(5, tonumber(Config.get("wh_interval_min")) or 60) * 60
    if (os.clock() - lastSummaryAt) >= intervalSec then
        WebhookService.sendSummaryNow(fps)
    end
end

function WebhookService.destroy()
end

return WebhookService
