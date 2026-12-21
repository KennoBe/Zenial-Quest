local _, NS = ...
-- Preview, off by default: measures the player's own XP per hour from killing, per class and level, so the route model
-- can be matched to real values later. Stored only in ZenialQuestDB (never sent anywhere). Counted: XP gained in combat
-- or right after it, without quest XP (QUEST_TURNED_IN), without rested bonus and only solo (group XP is split).
-- Time = time in combat plus the pause before the next fight (up to PAUSE_CAP seconds).
local Q = NS.Quest
local Measure = {}
NS.Measure = Measure

local PAUSE_CAP = 60          -- a longer pause is no grinding any more (travel, AFK, a quest giver)
local AFTER_COMBAT = 2        -- XP from the last kill can arrive just after combat ends
local SETTLE = 0.3            -- QUEST_TURNED_IN and PLAYER_XP_UPDATE come in either order

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
    return nil
end
local function now() return tonumber(call(_G.GetTime)) or 0 end
local function on() return Q.db and Q.db.ui and Q.db.ui.measureGrind == true end

-- Table of the player's class and level: {xp, kills, fight, pause}.
local function bucket(level)
    local db = Q.db
    db.measure = type(db.measure) == "table" and db.measure or {}
    local _, class = call(_G.UnitClass, "player")
    class = class or "UNKNOWN"
    db.measure[class] = type(db.measure[class]) == "table" and db.measure[class] or {}
    local row = db.measure[class][level]
    if type(row) ~= "table" then
        row = {xp = 0, kills = 0, fight = 0, pause = 0}
        db.measure[class][level] = row
    end
    return row
end

local lastXp, lastMax, lastLevel
local combatStart, combatEnd, pendingPause = nil, nil, 0
local questXp = 0

local function readXp()
    lastXp = tonumber(call(_G.UnitXP, "player")) or 0
    lastMax = tonumber(call(_G.UnitXPMax, "player")) or 0
    lastLevel = tonumber(call(_G.UnitLevel, "player")) or 0
end

local function solo() return call(_G.IsInGroup) ~= true end
local function rested() return (tonumber(call(_G.GetXPExhaustion)) or 0) > 0 end

local function settle(gain, level)
    local fromQuest = math.min(gain, questXp)
    questXp = questXp - fromQuest
    gain = gain - fromQuest
    if gain <= 0 then return end
    local row = bucket(level)
    row.xp = row.xp + gain
    row.kills = row.kills + 1
end
Measure.Settle = settle

local function onXp()
    local oldXp, oldMax, oldLevel = lastXp, lastMax, lastLevel
    readXp()
    if not oldXp then return end
    local gain = lastLevel > oldLevel and (oldMax - oldXp) + lastXp or lastXp - oldXp
    if gain <= 0 or not on() then return end
    local fighting = combatStart ~= nil or (combatEnd and now() - combatEnd <= AFTER_COMBAT)
    if not fighting or not solo() or rested() then return end
    if _G.C_Timer and _G.C_Timer.After then
        _G.C_Timer.After(SETTLE, function() settle(gain, oldLevel) end)
    else
        settle(gain, oldLevel)
    end
end

function Measure.OnEvent(event, a, b)
    if not Q.db then return end
    if event == "PLAYER_REGEN_DISABLED" then
        local t = now()
        pendingPause = (combatEnd and t - combatEnd <= PAUSE_CAP) and (t - combatEnd) or 0
        combatStart = t
    elseif event == "PLAYER_REGEN_ENABLED" then
        if combatStart and on() and solo() then
            local row = bucket(lastLevel or tonumber(call(_G.UnitLevel, "player")) or 0)
            row.fight = row.fight + (now() - combatStart)
            row.pause = row.pause + pendingPause
        end
        combatStart, combatEnd, pendingPause = nil, now(), 0
    elseif event == "QUEST_TURNED_IN" then
        questXp = questXp + (tonumber(b) or 0)
        if _G.C_Timer and _G.C_Timer.After then
            _G.C_Timer.After(2, function() questXp = 0 end)       -- unused quest XP never eats later kills
        end
    elseif event == "PLAYER_XP_UPDATE" then
        if a == nil or a == "player" then onXp() end
    elseif event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
        readXp()
    end
end

-- XP per hour of a class and level, kills and hours behind it; nil without data.
function Measure.Rate(class, level)
    local all = Q.db and Q.db.measure
    local row = all and all[class] and all[class][level]
    if type(row) ~= "table" then return nil end
    local secs = row.fight + row.pause
    if secs <= 0 or row.kills <= 0 then return nil end
    return row.xp / secs * 3600, row.kills, secs / 3600
end

-- Lines for the settings page: the player's class, newest levels first (at most `count`).
function Measure.Summary(count)
    local _, class = call(_G.UnitClass, "player")
    local rows = Q.db and Q.db.measure and class and Q.db.measure[class]
    if type(rows) ~= "table" then return {} end
    local levels = {}
    for level in pairs(rows) do levels[#levels + 1] = level end
    table.sort(levels, function(x, y) return x > y end)
    local out = {}
    for _, level in ipairs(levels) do
        local rate, kills = Measure.Rate(class, level)
        if rate then out[#out + 1] = {level = level, rate = rate, kills = kills} end
        if #out >= (count or 5) then break end
    end
    return out
end

local events = CreateFrame("Frame")
for _, name in ipairs({"PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "QUEST_TURNED_IN", "PLAYER_XP_UPDATE",
    "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD"}) do
    pcall(events.RegisterEvent, events, name)
end
events:SetScript("OnEvent", function(_, event, a, b) Measure.OnEvent(event, a, b) end)
