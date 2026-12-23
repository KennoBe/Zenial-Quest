local _, NS = ...
-- Every client call of ZENIAL Quest. Each one is guarded; numbers and ids only, no text is parsed (language
-- independent). The quest log is only read, never changed: no header is expanded, nothing is selected or tracked.
-- Calls confirmed in the game with the probe (_dev/addons/ZenialQuest/API.md).
local A = {}
NS.Adapter = A

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e, f, g, h, i = pcall(fn, ...)
    if ok then return a, b, c, d, e, f, g, h, i end
    return nil
end

local function api(tbl, name)
    return type(tbl) == "table" and tbl[name] or nil
end

-- A value the game withholds (instances, combat): it must not be compared, counted with or concatenated.
local function secret(value)
    return type(_G.issecretvalue) == "function" and _G.issecretvalue(value) == true
end
A.Secret = secret

local function num(v)
    if type(v) == "number" and not secret(v) then return v end
    return nil
end

function A.Now() return call(_G.GetTime) or 0 end
function A.Combat() return call(_G.InCombatLockdown) == true end
-- Milliseconds of a precise clock, for the time slices.
function A.Clock()
    local ms = call(_G.debugprofilestop)
    if ms then return ms end
    return (call(_G.GetTime) or 0) * 1000
end

-- Faction letter, race and class bits (bit = 2 ^ (id - 1), as in the data set), level and experience.
function A.Player()
    local faction = call(_G.UnitFactionGroup, "player")
    local _, _, raceID = call(_G.UnitRace, "player")
    local _, _, classID = call(_G.UnitClass, "player")
    local p = {
        faction = faction == "Alliance" and "A" or (faction == "Horde" and "H" or nil),
        raceID = num(raceID), classID = num(classID),
        level = num(call(_G.UnitLevel, "player")) or 1,
        xp = num(call(_G.UnitXP, "player")) or 0,
        xpMax = num(call(_G.UnitXPMax, "player")) or 0,
    }
    p.race = p.raceID and 2 ^ (p.raceID - 1) or 0
    p.class = p.classID and 2 ^ (p.classID - 1) or 0
    return p
end

-- Name-Realm, the key of the saved data per character.
function A.CharacterKey()
    local name = call(_G.UnitName, "player") or "?"
    local realm = call(_G.GetNormalizedRealmName) or call(_G.GetRealmName) or ""
    return name .. "-" .. realm
end

-- Map of the game and position 0..1 on it; nil in places without a map (instances).
function A.Position()
    local mapID = num(call(api(C_Map, "GetBestMapForUnit"), "player"))
    if not mapID then return nil end
    local pos = call(api(C_Map, "GetPlayerMapPosition"), mapID, "player")
    if type(pos) ~= "table" then return mapID end
    local x, y
    if type(pos.GetXY) == "function" then x, y = call(pos.GetXY, pos) else x, y = pos.x, pos.y end
    x, y = num(x), num(y)
    if not x or not y or (x == 0 and y == 0) then return mapID end
    return mapID, x, y
end

-- Facing in radians (0 = north, counter-clockwise), or nil.
function A.Facing() return num(call(_G.GetPlayerFacing)) end

-- {[quest id] = true} of every quest the character has turned in.
function A.Completed()
    local out = {}
    local ids = call(api(C_QuestLog, "GetAllCompletedQuestIDs"))
    if type(ids) == "table" then
        for _, id in ipairs(ids) do
            if num(id) then out[id] = true end
        end
    end
    return out
end

local function objectives(id)
    local list = call(api(C_QuestLog, "GetQuestObjectives"), id)
    local out = {}
    if type(list) ~= "table" then return out end
    for i, o in ipairs(list) do
        if type(o) == "table" then
            -- withheld counts: rather no objectives than wrong ones (the path then keeps what it knows from the data)
            if secret(o.numFulfilled) or secret(o.numRequired) or secret(o.finished) then return {} end
            out[i] = {type = not secret(o.type) and type(o.type) == "string" and o.type or "", done = num(o.numFulfilled) or 0,
                need = num(o.numRequired) or 0, finished = o.finished == true}
        end
    end
    return out
end

-- The quest log: {[quest id] = {complete = bool, level = n, objectives = {{type, done, need, finished}}}}, and how many
-- places of it are in use: every quest counts, also those the data set does not have; headers and hidden entries do not.
function A.Log()
    local out, used = {}, 0
    local total = call(api(C_QuestLog, "GetNumQuestLogEntries"))
    if not num(total) then total = call(_G.GetNumQuestLogEntries) end
    total = num(total) or 0
    for i = 1, math.min(total, 300) do
        local id, level, header, hidden
        local info = call(api(C_QuestLog, "GetInfo"), i)
        if type(info) == "table" then
            id, level, header, hidden = num(info.questID), num(info.level), info.isHeader, info.isHidden
        else
            local _, l, _, h, _, _, _, qid = call(_G.GetQuestLogTitle, i)
            id, level, header = num(qid), num(l), h
        end
        if id and id > 0 and not header then
            if secret(hidden) or not hidden then used = used + 1 end
            local complete = call(api(C_QuestLog, "IsComplete"), id)
            local failed = call(api(C_QuestLog, "IsFailed"), id)
            complete = not secret(complete) and complete == true
            out[id] = {complete = complete, failed = not complete and not secret(failed) and failed == true, level = level, objectives = objectives(id)}
        end
    end
    return out, used
end

-- Places of the quest log, nil when the client does not say it.
function A.LogMax()
    local n = num(call(api(C_QuestLog, "GetMaxNumQuestsCanAccept")))
    return n and n > 0 and n or nil
end

-- Whether the character sits on a flight (the position on the way means nothing for the path).
function A.OnTaxi()
    local on = call(_G.UnitOnTaxi, "player")
    return not secret(on) and (on == true or on == 1)
end

-- Known flight points while the flight map is open: {[node id] = true} or nil.
function A.KnownTaxiNodes()
    local mapID = num(call(_G.GetTaxiMapID))
    local nodes = call(api(C_TaxiMap, "GetAllTaxiNodes"), mapID)
    if type(nodes) ~= "table" then return nil end
    local out = {}
    for _, n in ipairs(nodes) do
        -- state 0 = here, 1 = reachable, 2 = not known yet (probe ZQ-P08)
        if type(n) == "table" and num(n.nodeID) and n.state ~= 2 then out[n.nodeID] = true end
    end
    return out
end

-- Kind of instance the character is in ("party", "raid", "pvp", "arena", ...), nil in the open world.
function A.Instance()
    local inside, kind = call(_G.IsInInstance)
    if inside ~= true and inside ~= 1 then return nil end
    return type(kind) == "string" and kind ~= "none" and kind or nil
end

-- Seconds until the hearthstone is ready (0 = ready), nil without one in the bags or when the game withholds it.
local HEARTHSTONE = 6948
A.HEARTHSTONE = HEARTHSTONE
function A.HearthIn()
    local count = call(api(C_Item, "GetItemCount"), HEARTHSTONE) or call(_G.GetItemCount, HEARTHSTONE)
    if not num(count) or count < 1 then return nil end
    local start, duration = call(api(C_Container, "GetItemCooldown"), HEARTHSTONE)
    if secret(start) or secret(duration) then return nil end
    if start == nil then start, duration = call(_G.GetItemCooldown, HEARTHSTONE) end
    if not num(start) or not num(duration) or duration <= 1.5 then return 0 end      -- 1.5 s: the global cooldown
    return math.max(0, start + duration - A.Now())
end

-- Title in the client's language, if the client knows the quest (also for turned-in quests).
function A.QuestTitle(id)
    local title = call(api(C_QuestLog, "GetTitleForQuestID"), id)
    if secret(title) then return nil end
    if type(title) == "string" and title ~= "" then return title end
    return nil
end

-- A clickable quest link (built by hand: the client's link function returns nothing for turned-in quests).
function A.QuestLink(id, level, name)
    return "|cffffff00|Hquest:" .. id .. ":" .. (level or 0) .. "|h[" .. name .. "]|h|r"
end

-- Name of an NPC from the client cache (only for NPCs the client has seen), or nil.
function A.NpcName(id)
    local info = call(api(C_TooltipInfo, "GetHyperlink"), "unit:Creature-0-0-0-0-" .. id .. "-0000000000")
    local line = type(info) == "table" and type(info.lines) == "table" and info.lines[1]
    local text = type(line) == "table" and line.leftText
    if secret(text) then return nil end
    if type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Map waypoint with the game's own arrow (on the player's click only).
function A.SetWaypoint(mapID, x, y)
    if call(api(C_Map, "CanSetUserWaypointOnMap"), mapID) ~= true then return false end
    local point = call(api(UiMapPoint, "CreateFromCoordinates"), mapID, x, y)
    if not point then return false end
    call(api(C_Map, "SetUserWaypoint"), point)
    call(api(C_SuperTrack, "SetSuperTrackedUserWaypoint"), true)
    return true
end

-- Map id of the game for a zone of the data set (zones[z].m), or nil.
function A.MapOfZone(data, zone)
    local rec = data and data.zones and data.zones[zone]
    return rec and rec.m or nil
end

-- Writes a line into the chat frame (only for errors the player has to know about).
function A.Print(text)
    local frame = _G.DEFAULT_CHAT_FRAME
    if frame and type(frame.AddMessage) == "function" then call(frame.AddMessage, frame, "|cffd4a017ZENIAL Quest|r " .. text) end
end

-- ---- UI round 2: objective texts, quest log, quest tooltip, map names (display and clicks only)

-- Objective lines of a quest in the log, in the game's language (display only): {{text, done, need, finished, type,
-- index = place in the game's list}}.
function A.QuestObjectives(id)
    local list = call(api(C_QuestLog, "GetQuestObjectives"), id)
    local out = {}
    if type(list) ~= "table" then return out end
    for i, o in ipairs(list) do
        if type(o) == "table" and not secret(o.text) and not secret(o.numFulfilled) and not secret(o.finished) and type(o.text) == "string" and o.text ~= "" then
            out[#out + 1] = {text = o.text, done = num(o.numFulfilled) or 0, need = num(o.numRequired) or 0,
                finished = o.finished == true, index = i,
                type = not secret(o.type) and type(o.type) == "string" and o.type or ""}
        end
    end
    return out
end

-- Whether the quest is in the log now.
function A.InLog(id)
    if not num(id) then return false end
    local index = num(call(api(C_QuestLog, "GetLogIndexForQuestID"), id)) or num(call(_G.GetQuestLogIndexByID, id))
    if index and index > 0 then return true end
    return call(api(C_QuestLog, "IsOnQuest"), id) == true
end

-- Opens the world map on a map of the game, through C_Map.OpenWorldMap only and never in combat: the client's Lua
-- openers (OpenWorldMap, QuestMapFrame_OpenToQuestDetails, OpenQuestLog) taint the map frame when addon code calls them.
function A.OpenMap(mapID)
    if A.Combat() or not num(mapID) then return false end
    local open = api(C_Map, "OpenWorldMap")
    if not open then return false end
    return (pcall(open, mapID))
end

-- Opens the quest in the map's quest log: the quest selected, the map opened at its zone (on the player's click, out
-- of combat only). True when the map was opened.
function A.OpenQuest(id)
    if A.Combat() or not num(id) or not api(C_Map, "OpenWorldMap") then return false end
    call(api(C_QuestLog, "SetSelectedQuest"), id)
    local mapID = num(call(api(C_QuestLog, "GetQuestUiMapID"), id)) or num(call(_G.GetQuestUiMapID, id))
        or num(call(api(C_Map, "GetBestMapForUnit"), "player"))
    return mapID and A.OpenMap(mapID) or false
end

-- Name of a map in the client's language (language independent lookup by id).
function A.MapName(mapID)
    local info = call(api(C_Map, "GetMapInfo"), mapID)
    local name = type(info) == "table" and info.name
    if secret(name) then return nil end
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- The game's own quest tooltip on `tip`; false when the client refuses the link.
function A.QuestTooltip(tip, id)
    if type(tip) ~= "table" or type(tip.SetHyperlink) ~= "function" or not num(id) then return false end
    return pcall(tip.SetHyperlink, tip, "quest:" .. id) == true
end
