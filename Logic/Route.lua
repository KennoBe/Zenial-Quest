local _, NS = ...
-- ZENIAL Quest: the path of the character. Pure logic, no client calls: the adapter hands in the state of the game
-- as plain tables, this file builds world and planner, takes the start path, drops what is done, puts in what is
-- missing and simulates from where the character stands. Plan sections 6.2 to 6.4.
--
-- Use:  local route = NS.Route.New(input)        -- input: see below
--       route:Plan()                             -- builds everything; may call input.yield (time slices)
--       route:Update(state)                      -- after an event: new state, same order; returns true when the
--                                                -- order had to change (a new quest in the log)
--       route.steps, route.offPath               -- for the interface
--       route:Improve(passes)                    -- background improvement; true when the order changed
--       route:Reconsider()                       -- the character is off the way: near tasks first; true when the order
--                                                -- changed (only for a saving of SWITCH_SAVING)
--       route.logUsed, route.logMax              -- places of the quest log
--
-- input = {faction = "H" | "A", race = bit, class = bit, goal = "schnell" | "komplett", dungeons, elite,
--          classQuests (default true), skipQuests = {[qid] = true}, skipSteps = {[step key] = true}, skipWays (see below),
--          counts = {["<quest>:<objective>"] = number the log showed} or nil,
--          order = saved list of step keys or nil, yield = function or nil, state = state}
-- state = {level, xp, mapID, x, y (0..1 on that map), completed = {[qid] = true}, nodes = {[node id] = true},
--          bind = inn npc id of the hearthstone or nil, hearthIn = seconds until it is ready or nil,
--          inside = true in a dungeon,
--          logUsed, logMax = places of the quest log in use (every quest, also those the data does not have) and in all
--          (without them: the quests of `log` and 20),
--          log = {[qid] = {complete = bool, objectives = {{type = "monster" | "item" | "object" | "event" | "log",
--          done = number, need = number, finished = bool}, ...}}}}
--
-- A step key is "<quest id>A", "<quest id>T" or "<quest id>O<n>" as in Data/StartPaths.lua.
-- steps[1] may be a step without a quest: kind = "R" (ship, zeppelin) or "G" (kills until level `to`).
-- steps[1].lead = how the way to it starts, when not on foot: {kind = "F" (go to the flight master and fly) | "H" (use the
-- hearthstone), site = where to go now (nil for "H"), from, to = flight masters or the inn (Planner.FlightRecord, InnRecord),
-- key = stable key of this way: kind, start, end}. A step "R" has such a key too: step.wayKey.
-- input.skipWays = {[way key] = {step, section, c}} (R:LeaveWay makes the entry): ways the player left out. While the step
-- they lead to comes first, the way to it goes on foot: no lead, no line in `before`, no step "R". The quest and the
-- order stay. Entries whose step is done or gone, or of another section or continent, are taken out of the table.
-- steps[i] = {key, kind = "A" | "O" | "T", quest = id, obj = n or nil, unit, task, site = site table or nil,
--             have, need (from the log, objectives only), onTheWay (the simulation expects it done on the way),
--             before = {events before the step: {e = "grind" | "travel" | "hearth" | "flightpoint" | "bind", ...}},
--             at = seconds from now when the step is done, level = level when it is done}
-- offPath[i] = {quest = id, code, arg}: quests of the region that are not in the path, and quests in the log outside
--              it. Codes: the world's (see World.lua) plus "slow" (dropped by goal schnell, start path), "skipped"
--              (the player left it out), "skipStep" (only the step `key` is left out), "needs" (its prerequisite
--              arg was left out), "waits" (it needs quest arg, which waits itself), "waitStep" (the turn-in waits for the
--              left-out step arg), "logFull" (its accept waits for a free place in the log), "skipGrind" (kills until level arg left out, no quest), "failed" (in the log, but failed), "region" (in the log, but outside the region of the path).
local R = {}
NS.Route = R

R.MAX_QUEST_LEVEL = 20       -- as the start paths (stage 3: one region per race start)
R.SWITCH_SAVING = 30.0       -- a better order replaces the shown one only when it saves at least this many seconds
R.LOG_MAX = 20               -- places of the quest log when the state does not say it

local Route = {}
Route.__index = Route

local function keyOf(task)
    if task.kind == "O" then return task.quest.id .. "O" .. task.obj end
    return task.quest.id .. task.kind
end
R.KeyOf = keyOf

local function parseKey(key)
    local qid, kind, obj = string.match(key, "^(%d+)([AOT])(%d*)$")
    if not qid then return nil end
    return tonumber(qid), kind, tonumber(obj)
end
R.ParseKey = parseKey

-- Quests that will not come as long as the player leaves out what he left out: the quests, those with a left-out objective
-- that is still open, and every quest that needs one of them. They keep no section open (closed of FindSection).
-- input: faction, state, skipQuests, skipSteps
local followers = setmetatable({}, {__mode = "k"})           -- per data set: {[quest id] = {quests that name it as prerequisite}}
function R.Closed(input)
    local data = NS.Data and NS.Data[input.faction]
    local st = input.state or {}
    local completed, log = st.completed or {}, st.log or {}
    local out, todo = {}, {}
    local function close(qid) if not out[qid] then out[qid] = true; todo[#todo + 1] = qid end end
    for qid in pairs(input.skipQuests or {}) do close(qid) end
    for key in pairs(input.skipSteps or {}) do
        local qid, kind, obj = parseKey(key)
        if kind == "O" and not completed[qid] then
            local entry = log[qid]
            local o = entry and entry.objectives and entry.objectives[obj]
            if not (entry and entry.complete) and not (o and (o.finished or ((o.need or 0) > 0 and (o.done or 0) >= o.need))) then
                close(qid)
            end
        end
    end
    if not data or #todo == 0 then return out end
    local index = followers[data]
    if not index then
        index = {}
        for qid, rec in pairs(data.quests) do
            for _, list in ipairs({rec.pg or {}, rec.ps or {}}) do
                for _, p in ipairs(list) do index[p] = index[p] or {}; table.insert(index[p], qid) end
            end
        end
        followers[data] = index
    end
    while #todo > 0 do
        local p = table.remove(todo)
        for _, qid in ipairs(not completed[p] and index[p] or {}) do
            local rec, shut = data.quests[qid], false
            for _, q in ipairs(rec.pg or {}) do shut = shut or (out[q] and not completed[q]) end
            if not shut and #(rec.ps or {}) > 0 then         -- one of them is enough
                shut = true
                for _, q in ipairs(rec.ps) do shut = shut and out[q] and not completed[q] end
            end
            if shut and not completed[qid] and not log[qid] then close(qid) end
        end
    end
    return out
end

-- The start of the faction whose race bit matches, or nil (Skyborne).
function R.FindStart(faction, race)
    local paths = NS.StartPaths and NS.StartPaths[faction]
    if not paths then return nil end
    local names = {}
    for name in pairs(paths.starts) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local start = paths.starts[name]
        if start.race == race then return start, name end
    end
    return nil
end

-- closed (optional): quests that will not come in the path (left out, or the world cannot plan them).
local function hasOpen(steps, completed, closed)
    for _, key in ipairs(steps or {}) do
        local qid = parseKey(key)
        if qid and not completed[qid] and not (closed and closed[qid]) then return true end
    end
    return false
end

local function anyIn(steps, log)
    for _, key in ipairs(steps or {}) do
        local qid = parseKey(key)
        if qid and log[qid] then return true end
    end
    return false
end
R.START_OVERRUN = 3          -- the start path goes on this many levels past its end while its quests are in the log

-- Zone of the data set for a map id of the game, any zone (not only those of a world).
local function dataZone(data, mapID)
    if not (data and mapID) then return nil end
    for z, rec in pairs(data.zones) do
        if rec.m == mapID then return z end
    end
    return nil
end
R.DataZone = dataZone

local function contains(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then return true end
    end
    return false
end

-- The block chain of a race start and a goal (Data/Blocks.lua: one chain per start, a start may point to another one
-- with same = "<start>"). The own start's chain; without a start (Skyborne) or without a chain the first chain of
-- the faction. Returns the chain (list of blocks) and the name that prefixes its section keys, or nil.
function R.FindChain(faction, race, goal)
    local set = NS.Blocks and NS.Blocks[faction]
    local starts = set and set.starts
    if not starts then return nil end
    local function resolve(name)
        local entry = starts[name]
        for _ = 1, 3 do
            if entry and entry.same then entry = starts[entry.same] else break end
        end
        local chain = entry and entry.goals and (entry.goals[goal] or entry.goals.schnell)
        return chain
    end
    local _, own = R.FindStart(faction, race)
    local chain = own and resolve(own)
    if chain then return chain, own end
    local names = {}
    for name in pairs(starts) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        chain = resolve(name)
        if chain then return chain, name end
    end
    return nil
end

-- The part of the path for the character: the start path of the race while the level is below its end and quests of
-- it are open, else a zone block (Data/Blocks.lua) of the goal whose levels fit, the one with the character's zone
-- first. nil when nothing fits (no blocks, or above all of them).
-- input: faction, race, goal, state = {level, mapID, completed}, current = key of the section shown now (kept while
-- it still fits, so walking into another zone does not swap the block), closed = {[qid] = true} (see hasOpen),
-- leaveStart = true: not the start path (see LeaveStart); the block then has needed = {[qid] = true}, the open quests of
-- the start path that quests of the block need
-- Returns {key, kind = "start" | "block", zones, lo, hi, from, to, steps, fastSteps, open}. A block key is
-- "<start>:<goal><n>", the key of one zone of it "<start>:<goal><n>@<zone>".
function R.FindSection(input)
    local st = input.state or {}
    local level, completed = st.level or 1, st.completed or {}
    local goal = input.goal == "komplett" and "komplett" or "schnell"
    local chain, name = R.FindChain(input.faction, input.race, goal)
    chain, name = chain or {}, name or ""
    local prefix = name .. ":" .. goal
    local zone = dataZone(NS.Data and NS.Data[input.faction], st.mapID)
    local best, bestScore
    -- the player's own choice (step window header) holds while the block fits the level and has open quests:
    -- "<start>:<goal><block>" for the whole block, "<start>:<goal><block>@<zone>" for one zone of it (a key of the
    -- former format, without the start, matches nothing and is dropped by the caller)
    local pinnedKey = type(input.pinned) == "string" and input.pinned or ""
    local dungeon = tonumber(pinnedKey:match("^" .. R.DUNGEON_PREFIX .. "(%d+)$"))
    if dungeon then                                 -- a dungeon route holds while one of its quests is open
        local ds = R.DungeonSection(input, dungeon)
        if ds and hasOpen(ds.steps, completed, input.closed) then return ds end
    end
    local pinned, onlyZone = pinnedKey:match("^" .. prefix .. "(%d+)@?(%d*)$")
    pinned, onlyZone = tonumber(pinned), tonumber(onlyZone)
    local pb = pinned and chain[pinned]
    if pb and onlyZone and not contains(pb.zones, onlyZone) then pb = nil end
    if pb and pb.from <= level + 3 and pb.to > level - 3 and hasOpen(pb.steps, completed, input.closed) then
        if onlyZone then                            -- one zone: the world drops the quests of the other zones (closed)
            return {key = pinnedKey, kind = "block", zones = {onlyZone}, lo = pb.lo, hi = pb.hi, from = pb.from,
                to = pb.to, steps = pb.steps, fastSteps = goal == "schnell" and pb.steps or nil, open = false}
        end
        best = pinned
    end
    -- without a choice that fits: the start path first
    local start = R.FindStart(input.faction, input.race)
    if start and not best and not input.leaveStart then
        local path = start.goals[goal] or start.goals.schnell
        if path and hasOpen(path.steps, completed, input.closed) and (level < path.level
            or (level < path.level + R.START_OVERRUN and anyIn(path.steps, st.log or {}))) then
            local fast = start.goals.schnell
            return {key = "start", kind = "start", zones = start.zones, lo = 0, hi = R.MAX_QUEST_LEVEL, from = 1,
                to = path.level, steps = path.steps, fastSteps = fast and fast.steps or nil}
        end
    end
    for i, b in ipairs(best and {} or chain) do
        if b.from <= level + 1 and b.to > level - 3 and hasOpen(b.steps, completed, input.closed) then
            if input.current == prefix .. i then best = i; break end
            local score = (contains(b.zones, zone) and 0 or 10) + ((level >= b.from and level < b.to) and 0 or 5) + i / 100
            if not bestScore or score < bestScore then best, bestScore = i, score end
        end
    end
    if not best then                                -- between two blocks (its kills come as a step) or above those done: the next one
        for i, b in ipairs(chain) do
            if b.to > level and hasOpen(b.steps, completed, input.closed) then best = i; break end
        end
    end
    if not best then return nil end
    local b = chain[best]
    return {key = prefix .. best, kind = "block", zones = b.zones, lo = b.lo, hi = b.hi, from = b.from, to = b.to,
        steps = b.steps, fastSteps = goal == "schnell" and b.steps or nil, open = b.open and true or false,
        needed = input.leaveStart and start and R.NeededOfStart(input, start, b) or nil}
end

-- The last block of the chain: the section when FindSection has none because nothing is open any more. Its path is empty, or
-- holds what is left of it. nil without a chain (no path for this race or level).
function R.LastSection(input)
    local goal = input.goal == "komplett" and "komplett" or "schnell"
    local chain, name = R.FindChain(input.faction, input.race, goal)
    local b = chain and chain[#chain]
    return b and {key = name .. ":" .. goal .. #chain, kind = "block", zones = b.zones, lo = b.lo, hi = b.hi, from = b.from, to = b.to,
        steps = b.steps, fastSteps = goal == "schnell" and b.steps or nil, open = b.open and true or false, last = true}
end

-- ------------------------------------------------------------------ dungeon routes
-- A dungeon route holds every quest of one dungeon the character may take (race, class, not turned in), with the
-- prerequisites wherever they start, so whole quest chains are in it. A quest belongs to a dungeon when its quest zone
-- is the dungeon, it starts or ends inside, or all places of one objective lie inside (data places carry the dungeon id). The section key is
-- "dungeon:<id>"; the section shows the dungeon as its zone and builds the world over the zones of all its places.
R.DUNGEON_PREFIX = "dungeon:"
R.DUNGEON_ABOVE = 3          -- quests up to this many levels above the character are planned, higher ones wait (level)
R.DUNGEON_BELOW = 8          -- the choice offers a dungeon while one of its quests is at most this far below the level
local PLACE_ZONE, PLACE_DUNGEON = 1, 11

local dungeonIndex = setmetatable({}, {__mode = "k"})        -- per data set: {[dungeon id] = {quest ids}}
local function questsOfDungeons(data)
    local index = dungeonIndex[data]
    if index then return index end
    index = {}
    local places = data.places or {}
    local dungeons = {}                                      -- ids that places name as their dungeon
    for _, place in ipairs(places) do
        local d = place[PLACE_DUNGEON]
        if d and d ~= 0 then dungeons[d] = true end
    end
    local ids = {}
    for qid in pairs(data.quests) do ids[#ids + 1] = qid end
    table.sort(ids)
    for _, qid in ipairs(ids) do
        local rec, found = data.quests[qid], {}
        if rec.z and dungeons[rec.z] then found[rec.z] = true end
        local function look(list)
            for _, p in ipairs(list or {}) do
                local d = places[p] and places[p][PLACE_DUNGEON]
                if d and d ~= 0 then found[d] = true end
            end
        end
        for _, group in ipairs({rec.s or {}, rec.e or {}}) do
            for _, ent in ipairs(group) do look(ent[3]) end
        end
        -- an objective counts only when all its places lie in dungeons: one spawn of many inside (a Well Stone of
        -- "Rite of Vision" in Maraudon, wool for a city donation) does not make the quest a dungeon quest
        for _, o in ipairs(rec.o or {}) do
            local inside = #(o.p or {}) > 0
            for _, p in ipairs(o.p or {}) do
                local d = places[p] and places[p][PLACE_DUNGEON]
                if not d or d == 0 then inside = false; break end
            end
            if inside then look(o.p) end
        end
        for d in pairs(found) do
            if data.zones[d] then
                index[d] = index[d] or {}
                table.insert(index[d], qid)
            end
        end
    end
    dungeonIndex[data] = index
    return index
end

local function takes(rec, input)
    return rec ~= nil and NS.World.Takes(rec, input.race or 0, input.class or 0)
end

-- Whether the data knows where the quest starts (a quest from an item without a place cannot be planned).
local function startKnown(rec)
    for _, ent in ipairs(rec.s or {}) do
        if #(ent[3] or {}) > 0 then return true end
    end
    return false
end

-- Quests of the dungeon the character may still take: list of quest ids, ascending.
local function openDungeonQuests(data, id, input, completed)
    local out = {}
    for _, qid in ipairs(questsOfDungeons(data)[id] or {}) do
        local rec = data.quests[qid]
        if not completed[qid] and takes(rec, input) and startKnown(rec) then out[#out + 1] = qid end
    end
    return out
end

-- The dungeon quests and every prerequisite (all of a group, each of "one of", main quests), not turned in: a set.
local function withPrerequisites(data, list, input, completed)
    local parentOf = {}
    for qid, rec in pairs(data.quests) do
        for _, c in ipairs(rec.ch or {}) do parentOf[c] = qid end
    end
    local set, todo = {}, {}
    for _, qid in ipairs(list) do set[qid] = true; todo[#todo + 1] = qid end
    while #todo > 0 do
        local rec = data.quests[table.remove(todo)]
        local needs = {}
        for _, p in ipairs(rec.pg or {}) do needs[#needs + 1] = p end
        for _, p in ipairs(rec.ps or {}) do needs[#needs + 1] = p end
        if rec.pa and rec.pa ~= 0 then needs[#needs + 1] = rec.pa end
        for _, p in ipairs(needs) do
            if not set[p] and not completed[p] and takes(data.quests[p], input) then
                set[p] = true; todo[#todo + 1] = p
            end
        end
    end
    for qid in pairs(set) do
        local parent = parentOf[qid]
        if parent and not completed[parent] and takes(data.quests[parent], input) then set[parent] = true end
    end
    return set
end

-- Dungeons the player may choose now: list of {key, dungeon, count, from, to, soon} (count = open quests of the dungeon,
-- from/to = their quest levels, soon = the lowest level of those that fit now), by that level. A dungeon counts while one open quest can be taken soon
-- (required level at most DUNGEON_ABOVE above) and is not far below the character.
function R.DungeonChoices(input)
    local data = NS.Data and NS.Data[input.faction]
    if not data then return {} end
    local st = input.state or {}
    local level, completed, closed = st.level or 1, st.completed or {}, input.closed or {}
    local list = {}
    for id in pairs(questsOfDungeons(data)) do
        local count, from, to, soon, soonFrom = 0, nil, nil, false, nil
        for _, qid in ipairs(openDungeonQuests(data, id, input, completed)) do
            if not closed[qid] then
                local rec = data.quests[qid]
                local l, rl = rec.l or 1, rec.rl or 1
                count = count + 1
                from, to = math.min(from or l, l), math.max(to or l, l)
                if rl <= level + R.DUNGEON_ABOVE and l >= level - R.DUNGEON_BELOW then
                    soon, soonFrom = true, math.min(soonFrom or l, l)
                end
            end
        end
        if soon then
            list[#list + 1] = {key = R.DUNGEON_PREFIX .. id, dungeon = id, count = count, from = from, to = to,
                soon = soonFrom}
        end
    end
    table.sort(list, function(a, b)
        if a.soon ~= b.soon then return a.soon < b.soon end
        return a.dungeon < b.dungeon
    end)
    return list
end

-- The section of a dungeon route, or nil when the dungeon has no open quest for the character.
function R.DungeonSection(input, id)
    local data = NS.Data and NS.Data[input.faction]
    if not (data and data.zones[id]) then return nil end
    local st = input.state or {}
    local level, completed = st.level or 1, st.completed or {}
    local list = openDungeonQuests(data, id, input, completed)
    if #list == 0 then return nil end
    local only = withPrerequisites(data, list, input, completed)
    local zones, seen = {}, {}
    local function add(list2)
        for _, p in ipairs(list2 or {}) do
            local z = data.places[p] and data.places[p][PLACE_ZONE]
            if z and not seen[z] then seen[z] = true; zones[#zones + 1] = z end
        end
    end
    for qid in pairs(only) do
        local rec = data.quests[qid]
        for _, group in ipairs({rec.s or {}, rec.e or {}}) do
            for _, ent in ipairs(group) do add(ent[3]) end
        end
        for _, o in ipairs(rec.o or {}) do add(o.p) end
    end
    table.sort(zones)
    local steps = {}
    for _, qid in ipairs(list) do steps[#steps + 1] = qid .. "A" end
    local entrance, at = {}, {}                              -- the places of the dungeon, one per spot
    for pidx, place in ipairs(data.places) do
        if place[PLACE_DUNGEON] == id then
            local spot = place[PLACE_ZONE] .. ":" .. place[2] .. ":" .. place[3]
            if not at[spot] then at[spot] = true; entrance[#entrance + 1] = pidx end
        end
    end
    return {key = R.DUNGEON_PREFIX .. id, kind = "dungeon", dungeon = id, zones = {id}, worldZones = zones,
        only = only, entrance = entrance, lo = 0, hi = level + R.DUNGEON_ABOVE, steps = steps, open = true, all = true}
end

-- Zone blocks the player may choose now (the same goal, levels within reach, quests open), in chain order:
-- list of {key, zones, from, to}. Also while the start path runs, once a block is within reach.
function R.SectionChoices(input)
    local st = input.state or {}
    local level, completed = st.level or 1, st.completed or {}
    local goal = input.goal == "komplett" and "komplett" or "schnell"
    local list = {}
    local chain, name = R.FindChain(input.faction, input.race, goal)
    for i, b in ipairs(chain or {}) do
        if b.from <= level + 3 and b.to > level - 3 and hasOpen(b.steps, completed, input.closed) then
            list[#list + 1] = {key = name .. ":" .. goal .. i, zones = b.zones, from = b.from, to = b.to}
        end
    end
    return list
end

-- ------------------------------------------------------------------ a character who comes to the addon late
-- Open quests of the start path that open quests of the block need (direct or through others): a set, or nil.
function R.NeededOfStart(input, start, block)
    local data = NS.Data and NS.Data[input.faction]
    if not data then return nil end
    local completed = input.state and input.state.completed or {}
    local path, list, own = start.goals[input.goal] or start.goals.schnell, {}, {}
    for _, key in ipairs(block.steps) do
        local qid, kind = parseKey(key)
        if kind == "A" and not completed[qid] and data.quests[qid] then list[#list + 1] = qid; own[qid] = true end
    end
    local all, out = withPrerequisites(data, list, input, completed), nil
    for _, key in ipairs(path and path.steps or {}) do
        local qid = parseKey(key)
        if all[qid] and not own[qid] then out = out or {}; out[qid] = true end
    end
    return out
end

-- Seconds until the route reaches the level (kills after its end when it does not).
local function secondsTo(route, target)
    local trace = {}
    local secs, last = route.planner:Simulate(route.shown, nil, trace)
    for _, ev in ipairs(trace) do
        if ev.e == "level" and ev.level >= target then return ev.t end
        if ev.e == "grind" and ev.to >= target then return ev.t + ev.secs end
    end
    local level = math.floor(last + 1e-9)
    return secs + route.planner:GrindToLevel(level, (last - level) * (route.world.xpForLevel[level] or 0), target)
end

-- Whether the rest of the start path is not worth it for this character: goal "schnell", several of its open quests lie far
-- below the level, and the zone block that fits brings the next levels sooner. Plans both, so only when the caller has no
-- answer yet. input as for FindSection and New.
R.OUTGROWN = 5               -- levels a quest lies below the character
R.OUTGROWN_QUESTS = 3
function R.LeaveStart(input)
    if input.goal == "komplett" or input.leaveStart then return false end
    local st = input.state or {}
    local level, completed, log = st.level or 1, st.completed or {}, st.log or {}
    local data, section = NS.Data and NS.Data[input.faction], R.FindSection(input)
    if not data or not section or section.kind ~= "start" then return false end
    local low = 0
    for _, key in ipairs(section.steps) do
        local qid, kind = parseKey(key)
        local rec = data.quests[qid]
        if kind == "A" and rec and not completed[qid] and not log[qid] and not (input.closed and input.closed[qid])
            and level - (rec.l or 1) > R.OUTGROWN then low = low + 1 end
    end
    if low < R.OUTGROWN_QUESTS then return false end
    local function with(extra)
        local out = {}
        for k, v in pairs(input) do out[k] = v end
        for k, v in pairs(extra) do out[k] = v end
        return out
    end
    local block = R.FindSection(with({leaveStart = true}))
    if not block or block.from > level + 1 then return false end
    local target = math.floor(level) + 2
    local stay = secondsTo(R.New(with({section = section})):Plan(), target)
    return secondsTo(R.New(with({section = block})):Plan(), target) <= stay - R.SWITCH_SAVING
end

function R.New(input)
    local self = setmetatable({}, Route)
    self.input = input
    self.state = input.state or {}
    self.steps, self.offPath = {}, {}
    return self
end

-- Which game objectives belong to which objective task: same count = same order (checked with the probe on 19
-- quests: QuestieDB keeps the order of the game). Otherwise nil, and only "quest complete" counts.
local function objectiveMap(quest, entry)
    local objs = entry and entry.objectives or {}
    if #objs == #quest.objs and #objs > 0 then return objs end
    return nil
end

function Route:_world()
    local input = self.input
    local data = NS.Data and NS.Data[input.faction]
    assert(data, "Route: no data for the faction")
    local section = input.section or R.FindSection({faction = input.faction, race = input.race, goal = input.goal,
        state = self.state}) or {key = "none", kind = "none", zones = {}, steps = {}}
    self.section = section
    local zones = section.worldZones or section.zones or {}
    local active = {}
    for qid in pairs(self.state.log or {}) do active[qid] = true end
    local class = input.class
    if input.classQuests == false then class = 0 end
    local dungeonRoute = section.kind == "dungeon"
    self.worldActive = active
    self.world = NS.World.New(data, {race = input.race, class = class, zones = zones,
        maxQuestLevel = section.hi or R.MAX_QUEST_LEVEL, minQuestLevel = section.lo or 0,
        dungeons = dungeonRoute or input.dungeons, elite = dungeonRoute or input.elite, only = section.only,
        entrance = section.entrance, also = section.needed,
        openContinent = section.open, counts = input.counts,
        completed = self.state.completed or {}, active = active})
    self:_reasons()
    self.world:Relink(self:_avoid())
    self.planner = NS.Planner.New(self.world, {live = true, yield = input.yield, yieldEvery = input.yieldEvery,
        bindForReturns = true, game = true, grindSites = self.world:GrindSites(dataZone(data, self.state.mapID))})
end

-- For World:Relink: whether a quest will not be done now.
function Route:_avoid()
    local skip, log = self.input.skipQuests or {}, self.state.log or {}
    return function(qid)
        return skip[qid] or self.blocked[qid] or self.waiting[qid] or (log[qid] and log[qid].failed) or false
    end
end

-- Remaining units per objective task and the tasks that are done, from the log.
function Route:_progress()
    local world, log = self.world, self.state.log or {}
    local remaining, done = {}, {}
    for qid in pairs(self.state.completed or {}) do           -- turned in after the world was built
        local quest = world.quests[qid]
        if quest then
            for _, task in ipairs(quest.tasks) do done[task.id] = true end
        end
    end
    for qid, entry in pairs(log) do
        local quest = world.quests[qid]
        if quest then
            done[quest.accept.id] = true
            local map = objectiveMap(quest, entry)
            for i, task in ipairs(quest.objs) do
                local o = map and map[i]
                -- done: the game says so, or the count is full (a "speak to" objective can show 1/1 without the flag)
                if entry.complete or (o and (o.finished or (o.need and o.need > 0 and o.done and o.done >= o.need))) then
                    done[task.id] = true
                elseif o and o.need and o.done then
                    remaining[task.id] = math.max(0, o.need - o.done)
                end
            end
        end
    end
    return remaining, done
end

-- What is done, what waits for a left-out step and what cannot come: self.done, self.waiting, self.blocked.
function Route:_reasons()
    local remaining
    remaining, self.done = self:_progress()
    -- an objective the player left out: the quest cannot be turned in before it is done
    self.waiting = {}
    for key in pairs(self.input.skipSteps or {}) do
        local qid, kind, obj = parseKey(key)
        local task = kind == "O" and self.world:FindTask(qid, kind, obj)
        if task and not self.done[task.id] and (not self.waiting[qid] or key < self.waiting[qid]) then self.waiting[qid] = key end
    end
    self.blocked = self:_blocked()
    return remaining
end

function Route:_setState()
    local st, world = self.state, self.world
    -- anywhere in the data set: outside the section too, else the ways would start where the section starts
    local x, y, continent = world:PosOnMap(st.mapID, st.x, st.y)
    if not x and st.inside and self.section.kind == "dungeon" and self.section.entrance[1] then
        local zone                                          -- no position in there: at the entrance, where its steps are
        x, y, zone = world:PlacePos(self.section.entrance[1])
        continent = world:Continent(zone)
    end
    local accepted, count = {}, 0
    for qid in pairs(st.log or {}) do
        count = count + 1
        if world.quests[qid] then accepted[qid] = true end
    end
    self.logUsed, self.logMax = st.logUsed or count, st.logMax or R.LOG_MAX
    local remaining = self:_reasons()
    self.planner:SetView(nil)                               -- an improvement given up in the middle of _buildSteps
    self.planner:SetState({x = x, y = y, continent = continent, level = st.level or 1, xp = st.xp or 0, accepted = accepted,
        remaining = remaining, nodes = st.nodes, bind = st.bind, hearthIn = st.hearthIn, logUsed = self.logUsed,
        logMax = self.logMax})
end

-- Quests that cannot be accepted because of another quest: {[qid] = {code = "needs", root = the quest the player left out}}
-- or {code = "waits", root = the quest that waits for a left-out step or failed}. One of several alternative prerequisites
-- is enough; a main quest only has to be in the log.
function Route:_blocked()
    local world, log, completed = self.world, self.state.log or {}, self.state.completed or {}
    local skip, waiting = self.input.skipQuests or {}, self.waiting
    local blocked = {}
    local function gone(p)
        if not world.quests[p] or completed[p] then return nil end
        if skip[p] then return {code = "needs", root = p} end
        if waiting[p] or (log[p] and log[p].failed) then return {code = "waits", root = p} end
        return blocked[p]
    end
    local again = true
    while again do
        again = false
        for _, qid in ipairs(world.questIds) do
            local quest = world.quests[qid]
            if not blocked[qid] and not skip[qid] and not log[qid] then
                local why
                for _, p in ipairs(quest.pre_group or {}) do why = why or gone(p) end
                if not why and quest.pre_single and #quest.pre_single > 0 then
                    local all, first = true, nil
                    for _, p in ipairs(quest.pre_single) do
                        local g = gone(p)
                        if g then first = first or g elseif world.quests[p] then all = false end
                    end
                    if all then why = first end
                end
                if not why and quest.parent and quest.parent ~= 0 and not log[quest.parent] then why = gone(quest.parent) end
                if why then blocked[qid] = why; again = true end
            end
        end
    end
    return blocked
end

-- Whether a step can still come: not done, not left out, and no turn-in that waits for a left-out objective.
function Route:_open(task)
    return not self.done[task.id] and not (self.input.skipSteps or {})[keyOf(task)]
        and not (task.kind == "T" and self.waiting[task.quest.id])
end

-- Task ids of a list of step keys, without unknown, duplicate or finished ones.
function Route:_fromKeys(keys)
    local world, seq, seen = self.world, {}, {}
    for _, key in ipairs(keys or {}) do
        local qid, kind, obj = parseKey(key)
        local task = qid and world:FindTask(qid, kind, obj)
        if task and not seen[task.id] then
            seen[task.id] = true
            seq[#seq + 1] = task.id
        end
    end
    return seq
end

-- Drops what the game says is done and what the player left out.
function Route:_filter(seq)
    local tasks, out = self.world.tasks, {}
    local skipQ = self.input.skipQuests or {}
    local log, blocked = self.state.log or {}, self.blocked or {}
    for _, tid in ipairs(seq) do
        local task = tasks[tid]
        local qid = task.quest.id
        if self:_open(task) and not skipQ[qid] and not blocked[qid]
            and not (log[qid] and log[qid].failed) then out[#out + 1] = tid end
    end
    return out
end

-- The order with every task after what it needs, otherwise unchanged. Also what it needs through a quest that is not in the
-- order: a base order leaves such quests out, and there would be no place to put them in. (A prerequisite may also have
-- moved to an alternative, World:Relink.)
function Route:_ordered(seq)
    local before, place, fine = self.planner.before, {}, true
    for i, tid in ipairs(seq) do place[tid] = i end
    for i, tid in ipairs(seq) do
        for p in pairs(before[tid]) do
            if place[p] and place[p] > i then fine = false end
        end
    end
    if fine then return seq end
    local state, out = {}, {}
    local function put(tid)
        if state[tid] then return end
        state[tid] = true
        for i = place[tid] + 1, #seq do                     -- the ones before it are there already
            if before[tid][seq[i]] then put(seq[i]) end
        end
        out[#out + 1] = tid
    end
    for _, tid in ipairs(seq) do put(tid) end
    return out
end

-- Whether a quest that is not in the log belongs in the path by itself.
function Route:_wanted(quest, fromStart)
    local qid = quest.id
    if self.section and self.section.all then return true end       -- a dungeon route: every quest of its world
    if self.section and self.section.needed and self.section.needed[qid] then return true end
    if self.required and self.required[qid] then return true end
    if self.input.goal ~= "komplett" and fromStart[qid] == nil and self.slow[qid] then return false end
    return self.input.goal == "komplett" or fromStart[qid] == true or quest.class_quest or quest.type ~= 0
end

-- Quests that the quests of the path need and that are still to be done: they belong in it too, also when the section's own
-- order counts them as done in an earlier section or goal "schnell" found them slow. Else the follow-up could not be
-- accepted. Once per plan.
function Route:_require()
    local world, before = self.world, self.planner.before
    local skip, log, fromStart = self.input.skipQuests or {}, self.state.log or {}, self:_fromStart()
    local required = {}
    self.required = nil
    for _, qid in ipairs(world.questIds) do
        local quest = world.quests[qid]
        if not log[qid] and not skip[qid] and not self.blocked[qid] and self:_wanted(quest, fromStart) then
            for tid in pairs(before[quest.accept.id]) do required[world.tasks[tid].quest.id] = true end
        end
    end
    self.required = required
end

function Route:_fromStart()
    local out = {}
    for _, tid in ipairs(self:_fromKeys(self:_startSteps())) do out[self.world.tasks[tid].quest.id] = true end
    return out
end

-- Quests that are only partly in the order: one given up again needs its accept step (or leaves the path when only the
-- log had brought it in), an objective that was done and is open again, a step the player took back.
function Route:_repair(seq)
    local tasks, quests = self.world.tasks, self.world.quests
    local log = self.state.log or {}
    local have, order, seen = {}, {}, {}
    for _, tid in ipairs(seq) do
        have[tid] = true
        local qid = tasks[tid].quest.id
        if not seen[qid] then seen[qid] = true; order[#order + 1] = qid end
    end
    local fromStart, drop, put
    for _, qid in ipairs(order) do
        local quest, missing = quests[qid], {}
        for _, task in ipairs(quest.tasks) do
            if not have[task.id] and self:_open(task) then missing[#missing + 1] = task end
        end
        if #missing > 0 then
            fromStart = fromStart or self:_fromStart()
            if not log[qid] and missing[1] == quest.accept and not self:_wanted(quest, fromStart) then
                drop = drop or {}
                drop[qid] = true
            else
                put = put or {}
                put[#put + 1] = missing
            end
        end
    end
    if drop then
        local kept = {}
        for _, tid in ipairs(seq) do
            if not drop[tasks[tid].quest.id] then kept[#kept + 1] = tid end
        end
        seq = kept
    end
    for _, missing in ipairs(put or {}) do seq = self.planner:_insertChain(seq, missing) end
    return seq
end

-- Quests that belong in the path but are not in the given order: class quests, quests of a switch, quests in the
-- log, and with goal "komplett" every quest of the world. In the planner's order (level, prerequisites first).
function Route:_missing(seq)
    local tasks, have = self.world.tasks, {}
    for _, tid in ipairs(seq) do have[tasks[tid].quest.id] = true end
    local input, log = self.input, self.state.log or {}
    -- the start path of the goal, not the saved order: a quest the player took back is missing from the saved order
    local fromStart = self:_fromStart()
    local out = {}
    for _, quest in ipairs(self.planner:_order()) do
        local qid = quest.id
        -- a quest the start path left out (goal schnell drops slow ones) stays out unless it is in the log
        if not have[qid] and not (input.skipQuests or {})[qid] and not self.blocked[qid]
            and not (log[qid] and log[qid].failed) and (log[qid] or self:_wanted(quest, fromStart)) then
            out[#out + 1] = quest
        end
    end
    return out
end

function Route:_insert(seq, quests)
    for _, quest in ipairs(quests) do
        local chain = {}
        for _, task in ipairs(quest.tasks) do
            if self:_open(task) then chain[#chain + 1] = task end
        end
        if #chain > 0 then seq = self.planner:_insertChain(seq, chain) end
    end
    return seq
end

-- Steps of the planned order of the section (start path or zone block) for the goal.
function Route:_startSteps()
    if self.section and self.section.kind == "dungeon" then return {} end     -- no planned order: built from the quests
    return self.section and self.section.steps or {}
end

-- The base order: the saved one, else the start path of the goal.
function Route:_base()
    local input = self.input
    if input.order and #input.order > 0 then return input.order end
    return self:_startSteps()
end

-- Quests of the world that the start path of goal "schnell" left out on purpose (slower than grinding).
function Route:_slowSet()
    local slow = {}
    local fast = self.section and self.section.fastSteps
    if self.input.goal == "komplett" or not fast then return slow end
    local inPath = {}
    for _, key in ipairs(fast) do
        local qid = parseKey(key)
        if qid then inPath[qid] = true end
    end
    for _, qid in ipairs(self.world.questIds) do
        local quest = self.world.quests[qid]
        if not inPath[qid] and not quest.class_quest and quest.type == 0
            and not (self.section.needed and self.section.needed[qid]) then slow[qid] = true end
    end
    return slow
end

function Route:Plan()
    self.rebuild = false
    self.worldCompleted = {}
    for qid in pairs(self.state.completed or {}) do self.worldCompleted[qid] = true end
    self.failed = {}
    for qid, entry in pairs(self.state.log or {}) do self.failed[qid] = entry.failed or nil end
    self:_world()
    self:_setState()
    self.base = self:_base()
    self.slow = self:_slowSet()
    self:_require()
    local seq = self:_filter(self:_fromKeys(self.base))
    if self.input.order and not self.planner:Valid(seq) then  -- a saved order from older data: start again
        self.input.order = nil
        self.base = self:_base()
        seq = self:_filter(self:_fromKeys(self.base))
    end
    seq = self:_repair(self:_ordered(seq))
    seq = self:_insert(seq, self:_missing(seq))
    self.seq = seq
    self:_describe()
    return self
end

-- Whether a quest that excludes this one is still in the world.
function Route:_rival(quest)
    for _, other in ipairs(quest.excl or {}) do
        if self.world.quests[other] then return true end
    end
    return false
end

-- New state, same world. Puts in quests that are new in the log; returns true when the order changed.
-- self.rebuild becomes true when a quest was turned in since the world was built that the world cannot follow by
-- itself: one outside the region (it may open quests the world struck) or one with exclusive partners. The same for a quest
-- that came into the log and is not in the world (or has exclusive partners there), for one that failed or was given up since,
-- and when quests that had to wait can come again. The caller then runs Plan again in the background; a new plan knows the
-- log, so this happens once per change. Follow-up quests inside the region are in the world already.
function Route:Update(state)
    local old = self.worldCompleted or {}
    if self.nextRun and not state.inside and self.state.inside then self.rebuild = true end      -- out of the dungeon: the next run
    -- the levels of a dungeon route go up with the character (DungeonSection): quests that were too high come in
    if self.section.kind == "dungeon" and (state.level or 1) + R.DUNGEON_ABOVE > self.section.hi then
        for _, skip in pairs(self.world.skipCode) do
            if skip[1] == "level" and skip[2] <= state.level + R.DUNGEON_ABOVE then self.rebuild = true end
        end
    end
    self.state = state
    local log = state.log or {}
    for qid in pairs(state.completed or {}) do
        if not old[qid] then
            local quest = self.world.quests[qid]
            -- one the player had left out and did all the same: its follow-ups come back
            if not quest or (quest.excl and #quest.excl > 0) or (self.input.skipQuests or {})[qid] then self.rebuild = true end
        end
    end
    local unknown = false
    for qid, entry in pairs(log) do
        local quest = self.world.quests[qid]
        if not quest and not self.world.skipped[qid] then unknown = true end
        if not self.worldActive[qid] and (not quest or self:_rival(quest)) then self.rebuild = true end
        if entry.failed and not self.failed[qid] then self.rebuild = true end
    end
    local planned
    for qid in pairs(self.worldActive) do                    -- given up: only a quest of the section's own order stays as it is
        if not log[qid] and not (state.completed or {})[qid] then
            planned = planned or self:_fromStart()
            local quest = self.world.quests[qid]
            if not planned[qid] or not quest or (quest.excl and #quest.excl > 0) then self.rebuild = true end
        end
    end
    local blocked = self.blocked
    self:_setState()
    for qid in pairs(blocked) do
        if not self.blocked[qid] and not log[qid] and not (state.completed or {})[qid] then self.rebuild = true end
    end
    if self.world:Satisfy(state.completed or {}, self:_avoid()) then self.planner:Relinked() end
    local pause = self.input.yield or function() end         -- the pieces between two simulations stay short as well
    pause()
    local seq = self:_filter(self.seq)
    -- an improvement that was interrupted by this event: what it had found so far
    if self.better then
        local order = self:_filter(self.better)
        self.better = nil
        if #order == #seq and self.planner:Valid(order)
            and self.planner:Cost(order) <= self.planner:Cost(seq) - R.SWITCH_SAVING then seq = order end
    end
    local before = #seq
    seq = self:_ordered(seq)
    pause()
    seq = self:_repair(seq)
    pause()
    local missing = {}
    for _, quest in ipairs(self:_missing(seq)) do
        if log[quest.id] then missing[#missing + 1] = quest end
    end
    seq = self:_insert(seq, missing)
    self.seq = seq
    pause()
    self:_describe()
    return #seq ~= before or unknown
end

-- Order as step keys (saved per character, so the path stays the same after a reload).
function Route:Keys()
    local out = {}
    for i, tid in ipairs(self.seq or {}) do out[i] = keyOf(self.world.tasks[tid]) end
    return out
end

-- An order of the planned steps with the rest of self.seq behind it: what waits for a place in the log or for the next run.
function Route:_whole(order)
    local out, have = {}, {}
    for _, tid in ipairs(order) do out[#out + 1] = tid; have[tid] = true end
    for _, tid in ipairs(self.seq) do if not have[tid] then out[#out + 1] = tid end end
    return out
end

-- Background improvement. The new order is taken only when it saves at least SWITCH_SAVING seconds.
function Route:Improve(passes)
    local planner = self.planner
    local before = planner:Cost(self.seq)
    self.better = nil
    local better = planner:Improve(self.planned, passes or 1, nil, function(order) self.better = self:_whole(order) end)
    return self:_take(self:_whole(better), before)
end

-- Ends an improvement early: the best order so far, by the same rule. True when the order changed.
function Route:TakeBetter()
    if not self.better then return false end
    if self.better == self.seq then                         -- taken over already, but the steps were not finished
        self:_describe()
        self.better = nil
        return true
    end
    return self:_take(self.better, self.planner:Cost(self.seq))
end

function Route:_take(better, before)
    if self.planner:Cost(better) <= before - R.SWITCH_SAVING then
        self.seq, self.better = better, better
        self:_describe()
        self.better = nil
        return true
    end
    self.better = nil
    return false
end

-- The character stands where the order did not expect it: tasks near by come first, one after the other, as long as the
-- whole way gets shorter. The order changes only for a saving of SWITCH_SAVING seconds. True when it changed.
R.PULL_STEPS = 8             -- at most this many tasks
R.PULL_TRIES = 6             -- the nearest tasks tried for each
function Route:Reconsider()
    local planner = self.planner
    local seq = self.planned
    if #seq < 2 then return false end
    local start = planner:Cost(seq)
    local cost, at = start, planner.playerSite
    for front = 1, math.min(R.PULL_STEPS, #seq - 1) do       -- the last one has nothing behind it to pull
        local near = {}
        for i = front + 1, #seq do
            local best
            for _, s in ipairs(self.world.tasks[seq[i]].sites) do
                local d = planner:_run(at, s)
                if not best or d < best then best = d end
            end
            if best then near[#near + 1] = {best, i} end
        end
        table.sort(near, function(a, b)
            if a[1] ~= b[1] then return a[1] < b[1] end
            return a[2] < b[2]
        end)
        local best
        for n = 1, math.min(R.PULL_TRIES, #near) do
            local order = self:_pulled(seq, front, near[n][2])
            local c = planner:Cost(order, best and best.cost or cost)
            if c < (best and best.cost or cost) - 0.5 then best = {cost = c, order = order} end
        end
        if best then seq, cost = best.order, best.cost end
        local from, dist = at, nil                           -- the next ones near the place of this one
        for _, s in ipairs(self.world.tasks[seq[front]].sites) do
            local d = planner:_run(from, s)
            if not dist or d < dist then at, dist = s, d end
        end
    end
    if cost > start - R.SWITCH_SAVING then return false end
    self.seq = self:_whole(seq)
    self:_describe()
    return true
end

-- The order with the task at place i, and what it needs, moved to the place `front`.
function Route:_pulled(seq, front, i)
    local before, first, rest = self.planner.before[seq[i]], {}, {}
    for j = front, #seq do
        if j == i or (j < i and before[seq[j]]) then first[#first + 1] = seq[j] else rest[#rest + 1] = seq[j] end
    end
    local out = {}
    for j = 1, front - 1 do out[j] = seq[j] end
    for _, tid in ipairs(first) do out[#out + 1] = tid end
    for _, tid in ipairs(rest) do out[#out + 1] = tid end
    return out
end

-- A quest log has logMax places. Where the order would accept a quest with a full log, a quest that needs no further accept
-- is finished first (the cheapest of the next ones). When no quest of the path can free a place, the accepts and what
-- depends on them wait (self.deferred, code "logFull"): nothing is given up for the player. Returns the order of the
-- steps that are shown.
R.FREE_TRIES = 5
function Route:_fitLog(seq)
    local tasks, planner = self.world.tasks, self.planner
    self.deferred = {}
    local open, i = self.logUsed, 1
    while i <= #seq do
        local task = tasks[seq[i]]
        if task.kind == "T" then open = open - 1
        elseif task.kind == "A" then
            if open >= self.logMax then
                local best, tries = nil, 0
                for j = i + 1, #seq do
                    if tasks[seq[j]].kind == "T" and tries < R.FREE_TRIES then
                        local before, free = planner.before[seq[j]], true
                        for k = i, j - 1 do
                            if before[seq[k]] and tasks[seq[k]].kind == "A" then free = false; break end
                        end
                        if free then
                            tries = tries + 1
                            local order = self:_pulled(seq, i, j)
                            local c = planner:Cost(order, best and best.cost)
                            if not best or c < best.cost then best = {cost = c, order = order} end
                        end
                    end
                end
                if best then
                    seq = best.order
                    open = open - 1                         -- for the turn-in, which comes before any accept now
                    while tasks[seq[i]].kind ~= "T" do i = i + 1 end
                else
                    local after, kept = planner.after[seq[i]], {}
                    for j, tid in ipairs(seq) do
                        if j == i or (j > i and after[tid]) then self.deferred[#self.deferred + 1] = tid
                        else kept[#kept + 1] = tid end
                    end
                    seq = kept
                    i = i - 1
                end
            else
                open = open + 1
            end
        end
        i = i + 1
    end
    return seq
end

-- How the way to the first step starts when not on foot (see the header), from the events before it.
local function leadOf(step)
    for _, ev in ipairs(step.before) do
        if ev.e == "hearth" then return {kind = "H", to = ev.to, key = "H:" .. ev.to.npc} end
        if ev.e == "travel" and ev.flight then
            local from, to = ev.flight[1], ev.flight[2]
            return {kind = "F", site = from, from = from, to = to, key = "F:" .. from.node .. ":" .. to.node}
        end
        if ev.e == "travel" or ev.e == "grind" then return nil end
    end
    return nil
end

-- A ship or zeppelin on the way to the first step: a step of its own, the one the times count with (Planner.Crossing). The
-- way to the departure is in its `before`, the way from the arrival stays with the first step. nil without one.
function Route:_travelStep(steps)
    local data, st, first = self.world.data, self.state, steps[1]
    if not first then return nil end
    local function make(cross, before, at)
        local t, a, b = data.travel.transports[cross.transport], data.places[cross.depart], data.places[cross.arrive]
        return {key = "travel:" .. self.section.key, kind = "R", before = before, at = at,
            wayKey = "R:" .. t[1] .. ":" .. a[1] .. ":" .. b[1],
            site = {zone = a[1], zx = a[2], zy = a[3], x = a[4], y = a[5], kind = "transport"},
            transport = {kind = t[2], seconds = t[3], to = {zone = b[1], zx = b[2], zy = b[3], x = b[4], y = b[5]}}}
    end
    for i, ev in ipairs(first.before) do
        local cross = ev.e == "travel" and ev.cross
        if cross and cross.transport then
            local before, rest = {}, {}
            for j = 1, i - 1 do before[j] = first.before[j] end
            if cross.leg > 1.0 then before[i] = {e = "travel", t = ev.t, secs = cross.leg, from = ev.from, flight = cross.flight} end
            if (cross.onward or 0) > 1.0 then
                rest[1] = {e = "travel", t = ev.t + cross.secs, secs = cross.onward, to = ev.to, flight = cross.onwardFlight}
            end
            for j = i + 1, #first.before do rest[#rest + 1] = first.before[j] end
            first.before = rest
            return make(cross, before, ev.t + cross.secs)
        end
    end
    -- the position is unknown, the map is not: the simulation does not know that the character is on the other continent
    local here, target = dataZone(data, st.mapID), first.site
    if self.world:PosOnMap(st.mapID, st.x, st.y) or not (here and target and data.travel) then return nil end
    local from, to = self.world:Continent(here), self.world:Continent(target.zone)
    if from == nil or to == nil or from == to then return nil end
    local cross = NS.Planner.Crossing(data, {nodes = st.nodes}, from, to, target.x, target.y)
    return cross.transport and make(cross, {}) or nil
end

-- Kills that come before the next step because its level is missing: a step of its own with the place, so window, arrow
-- and map lead there. Short ones stay a line of the step. nil when there is none.
R.GRIND_STEP_SECS = 90
function Route:_grindStep(steps)
    local first = steps[1]
    for i, ev in ipairs(first and first.before or {}) do
        if ev.e == "grind" and not ev.gap and ev.mob and (ev.secs or 0) + (ev.way or 0) >= R.GRIND_STEP_SECS then
            local site, key = self.world.sites[ev.site], "grind:" .. ev.to
            local npc = tonumber(string.match(ev.mob, "^n(%d+)$"))
            if not site or not npc then return nil end
            local before = {}
            for j = 1, i - 1 do before[j] = first.before[j] end
            for _ = 1, i do table.remove(first.before, 1) end
            return {key = key, kind = "G", site = site, before = before, at = ev.t + ev.secs, level = ev.to, to = ev.to,
                kills = ev.kills, task = {unit = "kill", target = {"n", npc}, sites = {ev.site}}}
        end
    end
    return nil
end

-- Builds steps and offPath from the order and one simulation.
-- A dungeon route goes into the dungeon once: first everything outside it that does not wait for the run (prerequisite
-- quests done, dungeon quests accepted, objectives outside), then every step in the dungeon, then the rest (turn-ins).
-- A quest with a step in the dungeon that waits for a step after the run needs a second run: it leaves this route with
-- every quest that depends on it (self.nextRun, code "nextRun") and comes with the next run; self.seq keeps it. Who is in the
-- dungeon already (state.inside) does what is open in there first: nothing outside comes before it. Other sections keep
-- their order.
function Route:_oneRun(seq)
    self.nextRun = nil
    if not (self.section and self.section.kind == "dungeon") then return seq end
    local tasks, sites = self.world.tasks, self.world.sites
    local function inside(task)
        if #task.sites == 0 then return false end
        for _, sid in ipairs(task.sites) do
            if (sites[sid].dungeon or 0) == 0 then return false end
        end
        return true
    end
    local first = 1                                      -- where the character is: before the run or in it
    if self.state.inside then
        local outside = {}                               -- waits for something outside
        for _, tid in ipairs(seq) do
            local there = not inside(tasks[tid])
            for _, p in ipairs(tasks[tid].preds) do there = there or outside[p] end
            outside[tid] = there or nil
            if not there then first = 2 end
        end
    end
    local drop = {}
    while true do
        local phase, again = {}, false                   -- 1 before the run, 2 in it, 3 after it
        for _, tid in ipairs(seq) do
            local task, top = tasks[tid], first
            for _, p in ipairs(task.preds) do
                if phase[p] and phase[p] > top then top = phase[p] end
            end
            if inside(task) then
                if top == 3 and not drop[task.quest.id] then
                    for qid in pairs(self.planner:Dependents(task.quest.id)) do drop[qid] = true end
                    again = true
                end
                phase[tid] = 2
            else
                phase[tid] = top >= 2 and 3 or 1
            end
        end
        if again then
            local kept = {}
            for _, tid in ipairs(seq) do
                if not drop[tasks[tid].quest.id] then kept[#kept + 1] = tid end
            end
            seq = kept
        else
            local out = {}
            for p = 1, 3 do
                for _, tid in ipairs(seq) do
                    if phase[tid] == p then out[#out + 1] = tid end
                end
            end
            if next(drop) then self.nextRun = drop end
            return out
        end
    end
end

-- ------------------------------------------------------------------ ways the player left out
-- Continent the character is on, also when only the map is known.
function Route:_continent()
    local st, world = self.state, self.world
    local _, _, continent = world:PosOnMap(st.mapID, st.x, st.y)
    if continent ~= nil then return continent end
    local zone = dataZone(world.data, st.mapID)
    return zone and world:Continent(zone)
end

-- The step a way leads to: the step itself, or the one behind the ship.
local function wayTarget(steps)
    local first = steps[1]
    if first and first.kind == "R" then first = steps[2] end
    return first and first.key
end

-- Key and entry for input.skipWays to leave out how the way to the first step starts: its lead, else the ship itself; with
-- ship = true the ship, also when a flight leads to it. nil when the way is on foot anyway.
function Route:LeaveWay(ship)
    local first = self.steps[1]
    local key = first and (not ship and first.lead and first.lead.key or first.wayKey)
    local target = key and wayTarget(self.steps)
    if not target then return nil end
    return key, {step = target, section = self.section.key, c = self:_continent()}
end

-- What of input.skipWays counts now: nil, "foot", or "ship" when the ship is left out too. Takes out what is over.
function Route:_leftWays(steps)
    local ways = self.input.skipWays
    if not ways or next(ways) == nil then return nil end
    local target, open, here, found = wayTarget(steps), {}, self:_continent(), nil
    for _, tid in ipairs(self.shown) do open[keyOf(self.world.tasks[tid])] = true end
    for i = 1, math.min(2, #steps) do open[steps[i].key] = true end
    for key, entry in pairs(ways) do
        if type(entry) ~= "table" or entry.section ~= self.section.key or not open[entry.step]
            or (here ~= nil and entry.c ~= nil and entry.c ~= here) then
            ways[key] = nil                                 -- setting a present key to nil is allowed while walking
        elseif entry.step == target then
            if string.sub(key, 1, 1) == "R" then found = "ship" else found = found or "foot" end
        end
    end
    return found
end

-- The player left out the kills for a level, so quests that ask for it cannot be accepted yet (step.missing). What can be
-- done with the level of the character comes first; the others follow where the experience of it reaches their level, else
-- at the end. Only what is shown: self.seq keeps the planned order, which counts again with the level. nil without such a quest.
function Route:_doableFirst(steps, view)
    local missing = false
    for _, step in ipairs(steps) do missing = missing or step.missing ~= nil end
    if not missing then return nil end
    local tasks, planner, level = self.world.tasks, self.planner, self.state.level or 1
    local held, free = {}, {}
    for _, tid in ipairs(self.planned) do
        local task = tasks[tid]
        if task.kind == "A" and task.quest.req > level then
            held[tid] = true
            for other in pairs(planner.after[tid]) do held[other] = true end
        end
    end
    for _, tid in ipairs(self.planned) do if not held[tid] then free[#free + 1] = tid end end
    local trace, reached, last = {}, {}, nil                 -- the level after each of the free steps
    planner:SetView(view)
    planner:Simulate(free, nil, trace)
    planner:SetView(nil)
    local now = level
    for _, ev in ipairs(trace) do
        if ev.e == "grind" then now = ev.to
        elseif ev.e == "level" then now = ev.level; if last then reached[last] = now end
        elseif ev.task and ev.e ~= "missing" then last = ev.task.id; reached[last] = now end
    end
    local out, waiting = {}, {}
    now = level
    local function follow()                                  -- the waiting ones whose level is there and what they need is done
        local rest = {}
        for _, tid in ipairs(waiting) do
            local task = tasks[tid]
            local can = task.kind ~= "A" or task.quest.req <= now
            for p in pairs(planner.before[tid]) do can = can and not held[p] end
            if can then out[#out + 1] = tid; held[tid] = nil else rest[#rest + 1] = tid end
        end
        waiting = rest
    end
    for _, tid in ipairs(self.planned) do
        if held[tid] then waiting[#waiting + 1] = tid
        else out[#out + 1] = tid; now = reached[tid] or now end
        follow()
    end
    for _, tid in ipairs(waiting) do out[#out + 1] = tid end
    return self:_whole(out)
end

function Route:_describe()
    local noKills
    for key in pairs(self.input.skipSteps or {}) do
        local level = tonumber(string.match(key, "^grind:(%d+)$"))
        if level then noKills = noKills or {}; noKills[level] = true end
    end
    self.planned = self:_fitLog(self:_oneRun(self.seq))
    self.seq = self:_whole(self.planned)
    self.shown = self.planned
    local view = noKills and {noKills = noKills} or nil
    local steps = self:_buildSteps(view)
    local doable = view and self:_doableFirst(steps, view)
    if doable then
        self.shown = self:_fitLog(self:_oneRun(doable))
        steps = self:_buildSteps(view)
    end
    local left = self:_leftWays(steps)
    if left then steps = self:_buildSteps({noKills = noKills, foot = true}, left == "ship") end
    self.steps = steps
    self:_describeOff()
end

-- The steps of self.shown from one simulation. view: see Planner:SetView; noShip: without the ship to the first step.
function Route:_buildSteps(view, noShip)
    local world, planner = self.world, self.planner
    local tasks, sites = world.tasks, world.sites
    local trace, chosen = {}, {}
    planner:SetView(view)
    local secs, level = planner:Simulate(self.shown, nil, trace, chosen)
    planner:SetView(nil)
    self.seconds, self.endLevel = secs, level
    local log = self.state.log or {}
    local steps, byTask = {}, {}
    for i, tid in ipairs(self.shown) do
        local task = tasks[tid]
        local step = {key = keyOf(task), kind = task.kind, quest = task.quest.id, obj = task.obj, unit = task.unit,
            task = task, site = chosen[tid] and sites[chosen[tid]] or nil, before = {}}
        if task.kind == "O" then
            local map = objectiveMap(task.quest, log[task.quest.id])
            local o = map and map[task.obj]
            if o then step.have, step.need = o.done, o.need end
        end
        steps[i] = step
        byTask[tid] = step
    end
    local pending = {}
    for _, ev in ipairs(trace) do
        local e = ev.e
        if e == "grind" or e == "travel" or e == "hearth" or e == "flightpoint" or e == "bind" then
            pending[#pending + 1] = ev
        elseif e == "missing" then
            byTask[ev.task.id].missing = ev.level            -- the level the quest asks for and the character will not have
        elseif (e == "accept" or e == "objective" or e == "turnin" or e == "done_on_the_way") and ev.task then
            local step = byTask[ev.task.id]
            if step then
                step.before = pending
                pending = {}
                step.at, step.level = ev.t, ev.level
                if e == "done_on_the_way" then step.onTheWay = true end
            end
        end
    end
    local grind = self:_grindStep(steps)
    if grind then table.insert(steps, 1, grind) end
    local travel = self:_travelStep(steps)
    if noShip and steps[1] then                             -- to the step itself: no flight before or after the ship either
        local rest = {}
        for _, ev in ipairs(steps[1].before) do
            if ev.e ~= "travel" and ev.e ~= "hearth" then rest[#rest + 1] = ev end
        end
        steps[1].before = rest
    elseif travel then
        travel.missing = steps[1].missing
        table.insert(steps, 1, travel)
    end
    if steps[1] then steps[1].lead = leadOf(steps[1]) end
    return steps
end

-- What is not in the path, and why (self.offPath).
function Route:_describeOff()
    local world, tasks, log = self.world, self.world.tasks, self.state.log or {}
    local inPath = {}
    for _, tid in ipairs(self.shown) do inPath[tasks[tid].quest.id] = true end
    local off, deferred = {}, {}
    for _, tid in ipairs(self.deferred) do deferred[tasks[tid].quest.id] = true end
    local skipQ = self.input.skipQuests or {}
    for _, qid in ipairs(world.questIds) do
        if not inPath[qid] then
            if skipQ[qid] then off[#off + 1] = {quest = qid, code = "skipped"}
            elseif self.nextRun and self.nextRun[qid] then off[#off + 1] = {quest = qid, code = "nextRun"}
            elseif deferred[qid] then off[#off + 1] = {quest = qid, code = "logFull"}
            elseif log[qid] then
                if log[qid].failed then off[#off + 1] = {quest = qid, code = "failed"} end
            elseif self.blocked[qid] then off[#off + 1] = {quest = qid, code = self.blocked[qid].code, arg = self.blocked[qid].root}
            elseif self.slow[qid] then off[#off + 1] = {quest = qid, code = "slow"} end
        end
    end
    local left = {}
    for key in pairs(self.input.skipSteps or {}) do
        local qid, kind, obj = parseKey(key)
        local task = qid and not skipQ[qid] and world:FindTask(qid, kind, obj)
        if task and not self.done[task.id] then left[#left + 1] = {quest = qid, code = "skipStep", key = key, task = task} end
    end
    for qid, key in pairs(self.waiting) do
        if not skipQ[qid] and not self.blocked[qid] then
            left[#left + 1] = {quest = qid, code = "waitStep", key = key, arg = key, task = world.quests[qid].turnin}
        end
    end
    for key in pairs(self.input.skipSteps or {}) do
        local to = tonumber(string.match(key, "^grind:(%d+)$"))
        if to and to > (self.state.level or 1) then left[#left + 1] = {code = "skipGrind", key = key, arg = to} end
    end
    table.sort(left, function(a, b)
        if a.key ~= b.key then return a.key < b.key end
        return a.code < b.code                               -- "skipStep" before "waitStep"
    end)
    for _, entry in ipairs(left) do off[#off + 1] = entry end
    local struck = {}
    for qid in pairs(world.skipCode) do struck[#struck + 1] = qid end
    table.sort(struck)
    for _, qid in ipairs(struck) do
        local c = world.skipCode[qid]
        off[#off + 1] = {quest = qid, code = c[1], arg = c[2]}
    end
    local outside = {}
    for qid in pairs(log) do
        if not world.quests[qid] and not world.skipCode[qid] then outside[#outside + 1] = qid end
    end
    table.sort(outside)
    for _, qid in ipairs(outside) do off[#off + 1] = {quest = qid, code = "region"} end
    self.offPath = off
end
