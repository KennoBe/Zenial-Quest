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
--
-- input = {faction = "H" | "A", race = bit, class = bit, goal = "schnell" | "komplett", dungeons, elite,
--          classQuests (default true), skipQuests = {[qid] = true}, skipSteps = {[step key] = true},
--          counts = {["<quest>:<objective>"] = number the log showed} or nil,
--          order = saved list of step keys or nil, yield = function or nil, state = state}
-- state = {level, xp, mapID, x, y (0..1 on that map), completed = {[qid] = true}, nodes = {[node id] = true},
--          bind = inn npc id of the hearthstone or nil, hearthIn = seconds until it is ready or nil,
--          log = {[qid] = {complete = bool, objectives = {{type = "monster" | "item" | "object" | "event" | "log",
--          done = number, need = number, finished = bool}, ...}}}}
--
-- A step key is "<quest id>A", "<quest id>T" or "<quest id>O<n>" as in Data/StartPaths.lua.
-- steps[1] may be a step without a quest: kind = "R" (ship, zeppelin) or "G" (kills until level `to`).
-- steps[i] = {key, kind = "A" | "O" | "T", quest = id, obj = n or nil, unit, task, site = site table or nil,
--             have, need (from the log, objectives only), onTheWay (the simulation expects it done on the way),
--             before = {events before the step: {e = "grind" | "travel" | "hearth" | "flightpoint" | "bind", ...}},
--             at = seconds from now when the step is done, level = level when it is done}
-- offPath[i] = {quest = id, code, arg}: quests of the region that are not in the path, and quests in the log outside
--              it. Codes: the world's (see World.lua) plus "slow" (dropped by goal schnell, start path), "skipped"
--              (the player left it out), "skipStep" (only the step `key` is left out), "needs" (its prerequisite
--              arg was left out), "skipGrind" (kills until level arg left out, no quest), "failed" (in the log, but failed), "region" (in the log, but outside the region of the path).
local R = {}
NS.Route = R

R.MAX_QUEST_LEVEL = 20       -- as the start paths (stage 3: one region per race start)
R.SWITCH_SAVING = 30.0       -- a better order replaces the shown one only when it saves at least this many seconds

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
-- it still fits, so walking into another zone does not swap the block), closed = {[qid] = true} (see hasOpen)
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
    if start and not best then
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
        steps = b.steps, fastSteps = goal == "schnell" and b.steps or nil, open = b.open and true or false}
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
    self.world = NS.World.New(data, {race = input.race, class = class, zones = zones,
        maxQuestLevel = section.hi or R.MAX_QUEST_LEVEL, minQuestLevel = section.lo or 0,
        dungeons = dungeonRoute or input.dungeons, elite = dungeonRoute or input.elite, only = section.only,
        entrance = section.entrance,
        openContinent = section.open, counts = input.counts,
        completed = self.state.completed or {}, active = active})
    self.planner = NS.Planner.New(self.world, {live = true, yield = input.yield, yieldEvery = input.yieldEvery,
        bindForReturns = true})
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

function Route:_setState()
    local st, world = self.state, self.world
    local x, y
    local zone = st.mapID and world:MapZone(st.mapID)
    local continent
    if zone and st.x and st.y then
        x, y = world:WorldPos(zone, st.x * 100, st.y * 100)
        continent = world.data.zones[zone] and world.data.zones[zone].c
    end
    local accepted = {}
    for qid in pairs(st.log or {}) do
        if world.quests[qid] then accepted[qid] = true end
    end
    local remaining, done = self:_progress()
    self.done = done
    self.blocked = self:_blocked()
    self.planner:SetState({x = x, y = y, continent = continent, level = st.level or 1, xp = st.xp or 0, accepted = accepted,
        remaining = remaining, nodes = st.nodes, bind = st.bind, hearthIn = st.hearthIn})
end

-- Quests that cannot be accepted because the player left out a quest they need: {[qid] = the quest left out}. A quest in
-- the log is there already; one of several alternative prerequisites is enough.
function Route:_blocked()
    local world, log = self.world, self.state.log or {}
    local skip = self.input.skipQuests or {}
    local blocked = {}
    if not next(skip) then return blocked end
    local function gone(p)
        if not world.quests[p] or log[p] or (self.state.completed or {})[p] then return nil end
        return (skip[p] and p) or blocked[p]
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
                if not why and quest.parent and quest.parent ~= 0 then why = gone(quest.parent) end
                if why then blocked[qid] = why; again = true end
            end
        end
    end
    return blocked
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
    local skipQ, skipS = self.input.skipQuests or {}, self.input.skipSteps or {}
    local log, blocked = self.state.log or {}, self.blocked or {}
    for _, tid in ipairs(seq) do
        local task = tasks[tid]
        local qid = task.quest.id
        if not self.done[tid] and not skipQ[qid] and not blocked[qid] and not skipS[keyOf(task)]
            and not (log[qid] and log[qid].failed) then out[#out + 1] = tid end
    end
    return out
end

-- Whether a quest that is not in the log belongs in the path by itself.
function Route:_wanted(quest, fromStart)
    local qid = quest.id
    if self.section and self.section.all then return true end       -- a dungeon route: every quest of its world
    if self.input.goal ~= "komplett" and fromStart[qid] == nil and self.slow[qid] then return false end
    return self.input.goal == "komplett" or fromStart[qid] == true or quest.class_quest or quest.type ~= 0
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
    local skipS, log = self.input.skipSteps or {}, self.state.log or {}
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
            if not have[task.id] and not self.done[task.id] and not skipS[keyOf(task)] then missing[#missing + 1] = task end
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
            if not self.done[task.id] and not (self.input.skipSteps or {})[keyOf(task)] then
                chain[#chain + 1] = task
            end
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
        if not inPath[qid] and not quest.class_quest and quest.type == 0 then slow[qid] = true end
    end
    return slow
end

function Route:Plan()
    self.rebuild = false
    self.worldCompleted = {}
    for qid in pairs(self.state.completed or {}) do self.worldCompleted[qid] = true end
    self:_world()
    self:_setState()
    self.base = self:_base()
    self.slow = self:_slowSet()
    local seq = self:_repair(self:_filter(self:_fromKeys(self.base)))
    seq = self:_insert(seq, self:_missing(seq))
    if not self.planner:Valid(seq) then                       -- a saved order from older data: start again
        self.input.order = nil
        self.base = self:_base()
        seq = self:_repair(self:_filter(self:_fromKeys(self.base)))
        seq = self:_insert(seq, self:_missing(seq))
    end
    self.seq = seq
    self:_describe()
    return self
end

-- New state, same world. Puts in quests that are new in the log; returns true when the order changed.
-- self.rebuild becomes true when a quest was turned in since the world was built that the world cannot follow by
-- itself: one outside the region (it may open quests the world struck) or one with exclusive partners. The caller
-- then runs Plan again in the background. Follow-up quests inside the region are in the world already.
function Route:Update(state)
    local old = self.worldCompleted or {}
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
    for qid in pairs(log) do
        if not self.world.quests[qid] and not self.world.skipped[qid] then unknown = true end
    end
    self:_setState()
    local seq = self:_filter(self.seq)
    -- an improvement that was interrupted by this event: what it had found so far
    if self.better then
        local order = self:_filter(self.better)
        self.better = nil
        if #order == #seq and self.planner:Valid(order)
            and self.planner:Cost(order) <= self.planner:Cost(seq) - R.SWITCH_SAVING then seq = order end
    end
    local before = #seq
    seq = self:_repair(seq)
    local missing = {}
    for _, quest in ipairs(self:_missing(seq)) do
        if log[quest.id] then missing[#missing + 1] = quest end
    end
    seq = self:_insert(seq, missing)
    self.seq = seq
    self:_describe()
    return #seq ~= before or unknown
end

-- Order as step keys (saved per character, so the path stays the same after a reload).
function Route:Keys()
    local out = {}
    for i, tid in ipairs(self.seq or {}) do out[i] = keyOf(self.world.tasks[tid]) end
    return out
end

-- Background improvement. The new order is taken only when it saves at least SWITCH_SAVING seconds.
function Route:Improve(passes)
    local planner = self.planner
    local before = planner:Cost(self.seq)
    self.better = nil
    local better = planner:Improve(self.seq, passes or 1, nil, function(order) self.better = order end)
    return self:_take(better, before)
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

-- A ship or zeppelin when the character is on the other continent than the first step: the transport with the
-- shortest way from the character to its departure plus from its arrival to that step. nil when on the same
-- continent or the position is unknown.
function Route:_travelStep(steps)
    local data, st = self.world.data, self.state
    local here = dataZone(data, st.mapID)
    local target
    for _, step in ipairs(steps) do
        if step.site then target = step.site; break end
    end
    if not (here and target and data.travel) then return nil end
    local function continent(z) local rec = data.zones[z]; return rec and rec.c end
    local from, to = continent(here), continent(target.zone)
    if from == nil or to == nil or from == to then return nil end
    local px, py = self.world:PosOnMap(st.mapID, st.x, st.y)
    local places, best, bestDist = data.places, nil, nil
    for _, t in ipairs(data.travel.transports or {}) do
        for _, pair in ipairs({{t[4], t[5]}, {t[5], t[4]}}) do
            local a, b = places[pair[1]], places[pair[2]]
            if a and b and continent(a[1]) == from and continent(b[1]) == to then
                local d = math.sqrt((b[4] - target.x) ^ 2 + (b[5] - target.y) ^ 2)
                if px then d = d + math.sqrt((a[4] - px) ^ 2 + (a[5] - py) ^ 2) end
                if not bestDist or d < bestDist then best, bestDist = {t, a, b}, d end
            end
        end
    end
    if not best then return nil end
    local t, a, b = best[1], best[2], best[3]
    return {key = "travel:" .. self.section.key, kind = "R", before = {},
        site = {zone = a[1], zx = a[2], zy = a[3], x = a[4], y = a[5], kind = "transport"},
        transport = {kind = t[2], seconds = t[3], to = {zone = b[1], zx = b[2], zy = b[3], x = b[4], y = b[5]}}}
end

-- Kills that come before the next step because its level is missing: a step of its own with the place, so window, arrow
-- and map lead there. Short ones stay a line of the step. nil when there is none.
R.GRIND_STEP_SECS = 90
function Route:_grindStep(steps)
    local first = steps[1]
    for i, ev in ipairs(first and first.before or {}) do
        if ev.e == "grind" and not ev.gap and ev.mob and (ev.secs or 0) >= R.GRIND_STEP_SECS then
            local site, key = self.world.sites[ev.site], "grind:" .. ev.to
            local npc = tonumber(string.match(ev.mob, "^n(%d+)$"))
            if not site or not npc or (self.input.skipSteps or {})[key] then return nil end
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
-- every quest that depends on it (self.nextRun, code "nextRun") and comes with the next route of the dungeon. Other
-- sections keep their order.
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
    local drop = {}
    while true do
        local phase, again = {}, false                   -- 1 before the run, 2 in it, 3 after it
        for _, tid in ipairs(seq) do
            local task, top = tasks[tid], 1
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

function Route:_describe()
    self.seq = self:_oneRun(self.seq)
    local world, planner = self.world, self.planner
    local tasks, sites = world.tasks, world.sites
    local trace, chosen = {}, {}
    local secs, level = planner:Simulate(self.seq, nil, trace, chosen)
    self.seconds, self.endLevel = secs, level
    local log = self.state.log or {}
    local steps, byTask = {}, {}
    for i, tid in ipairs(self.seq) do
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
    if travel and not (self.input.skipSteps or {})[travel.key] then table.insert(steps, 1, travel) end
    self.steps = steps

    -- not in the path
    local inPath = {}
    for _, tid in ipairs(self.seq) do inPath[tasks[tid].quest.id] = true end
    local off = {}
    local skipQ = self.input.skipQuests or {}
    for _, qid in ipairs(world.questIds) do
        if not inPath[qid] then
            if skipQ[qid] then off[#off + 1] = {quest = qid, code = "skipped"}
            elseif self.nextRun and self.nextRun[qid] then off[#off + 1] = {quest = qid, code = "nextRun"}
            elseif log[qid] then
                if log[qid].failed then off[#off + 1] = {quest = qid, code = "failed"} end
            elseif self.blocked[qid] then off[#off + 1] = {quest = qid, code = "needs", arg = self.blocked[qid]}
            elseif self.slow[qid] then off[#off + 1] = {quest = qid, code = "slow"} end
        end
    end
    local left = {}
    for key in pairs(self.input.skipSteps or {}) do
        local qid, kind, obj = parseKey(key)
        local task = qid and not skipQ[qid] and world:FindTask(qid, kind, obj)
        if task and not self.done[task.id] then left[#left + 1] = {quest = qid, code = "skipStep", key = key, task = task} end
    end
    for key in pairs(self.input.skipSteps or {}) do
        local to = tonumber(string.match(key, "^grind:(%d+)$"))
        if to and to > (self.state.level or 1) then left[#left + 1] = {code = "skipGrind", key = key, arg = to} end
    end
    table.sort(left, function(a, b) return a.key < b.key end)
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
