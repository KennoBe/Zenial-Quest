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
--          order = saved list of step keys or nil, yield = function or nil, state = state}
-- state = {level, xp, mapID, x, y (0..1 on that map), completed = {[qid] = true}, nodes = {[node id] = true},
--          bind = inn npc id of the hearthstone or nil, hearthIn = seconds until it is ready or nil,
--          log = {[qid] = {complete = bool, objectives = {{type = "monster" | "item" | "object" | "event" | "log",
--          done = number, need = number, finished = bool}, ...}}}}
--
-- A step key is "<quest id>A", "<quest id>T" or "<quest id>O<n>" as in Data/StartPaths.lua.
-- steps[i] = {key, kind = "A" | "O" | "T", quest = id, obj = n or nil, unit, task, site = site table or nil,
--             have, need (from the log, objectives only), onTheWay (the simulation expects it done on the way),
--             before = {events before the step: {e = "grind" | "travel" | "hearth" | "flightpoint" | "bind", ...}},
--             at = seconds from now when the step is done, level = level when it is done}
-- offPath[i] = {quest = id, code, arg}: quests of the region that are not in the path, and quests in the log outside
--              it. Codes: the world's (see World.lua) plus "slow" (dropped by goal schnell, start path), "skipped"
--              (the player left it out), "region" (in the log, but outside the region of the path).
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

local function hasOpen(steps, completed)
    for _, key in ipairs(steps or {}) do
        local qid = parseKey(key)
        if qid and not completed[qid] then return true end
    end
    return false
end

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
-- it still fits, so walking into another zone does not swap the block)
-- Returns {key, kind = "start" | "block", zones, lo, hi, from, to, steps, fastSteps, open}. A block key is
-- "<start>:<goal><n>", the key of one zone of it "<start>:<goal><n>@<zone>".
function R.FindSection(input)
    local st = input.state or {}
    local level, completed = st.level or 1, st.completed or {}
    local goal = input.goal == "komplett" and "komplett" or "schnell"
    local start = R.FindStart(input.faction, input.race)
    if start then
        local path = start.goals[goal] or start.goals.schnell
        if path and level < path.level and hasOpen(path.steps, completed) then
            local fast = start.goals.schnell
            return {key = "start", kind = "start", zones = start.zones, lo = 0, hi = R.MAX_QUEST_LEVEL, from = 1,
                to = path.level, steps = path.steps, fastSteps = fast and fast.steps or nil}
        end
    end
    local chain, name = R.FindChain(input.faction, input.race, goal)
    if not chain then return nil end
    local prefix = name .. ":" .. goal
    local zone = dataZone(NS.Data and NS.Data[input.faction], st.mapID)
    local best, bestScore
    -- the player's own choice (step window header) holds while the block fits the level and has open quests:
    -- "<start>:<goal><block>" for the whole block, "<start>:<goal><block>@<zone>" for one zone of it (a key of the
    -- former format, without the start, matches nothing and is dropped by the caller)
    local pinnedKey = type(input.pinned) == "string" and input.pinned or ""
    local pinned, onlyZone = pinnedKey:match("^" .. prefix .. "(%d+)@?(%d*)$")
    pinned, onlyZone = tonumber(pinned), tonumber(onlyZone)
    local pb = pinned and chain[pinned]
    if pb and onlyZone and not contains(pb.zones, onlyZone) then pb = nil end
    if pb and pb.from <= level + 3 and pb.to > level - 3 and hasOpen(pb.steps, completed) then
        if onlyZone then                            -- one zone: the world drops the quests of the other zones (closed)
            return {key = pinnedKey, kind = "block", zones = {onlyZone}, lo = pb.lo, hi = pb.hi, from = pb.from,
                to = pb.to, steps = pb.steps, fastSteps = goal == "schnell" and pb.steps or nil, open = false}
        end
        best = pinned
    end
    for i, b in ipairs(best and {} or chain) do
        if b.from <= level + 1 and b.to > level - 3 and hasOpen(b.steps, completed) then
            if input.current == prefix .. i then best = i; break end
            local score = (contains(b.zones, zone) and 0 or 10) + ((level >= b.from and level < b.to) and 0 or 5) + i / 100
            if not bestScore or score < bestScore then best, bestScore = i, score end
        end
    end
    if not best then                                -- above the blocks done so far: the next one with open quests
        for i, b in ipairs(chain) do
            if b.to > level and b.from <= level + 3 and hasOpen(b.steps, completed) then best = i; break end
        end
    end
    if not best then return nil end
    local b = chain[best]
    return {key = prefix .. best, kind = "block", zones = b.zones, lo = b.lo, hi = b.hi, from = b.from, to = b.to,
        steps = b.steps, fastSteps = goal == "schnell" and b.steps or nil, open = b.open and true or false}
end

-- Zone blocks the player may choose now (the same goal, levels within reach, quests open), in chain order:
-- list of {key, zones, from, to}. Empty while the start path runs.
function R.SectionChoices(input)
    local st = input.state or {}
    local level, completed = st.level or 1, st.completed or {}
    local goal = input.goal == "komplett" and "komplett" or "schnell"
    local list = {}
    local current = R.FindSection(input)
    if not current or current.kind ~= "block" then return list end
    local chain, name = R.FindChain(input.faction, input.race, goal)
    for i, b in ipairs(chain or {}) do
        if b.from <= level + 3 and b.to > level - 3 and hasOpen(b.steps, completed) then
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
    local zones = section.zones or {}
    local active = {}
    for qid in pairs(self.state.log or {}) do active[qid] = true end
    local class = input.class
    if input.classQuests == false then class = 0 end
    self.world = NS.World.New(data, {race = input.race, class = class, zones = zones,
        maxQuestLevel = section.hi or R.MAX_QUEST_LEVEL, minQuestLevel = section.lo or 0, dungeons = input.dungeons, elite = input.elite,
        openContinent = section.open,
        completed = self.state.completed or {}, active = active})
    self.planner = NS.Planner.New(self.world, {live = true, yield = input.yield, yieldEvery = input.yieldEvery})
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
    if zone and st.x and st.y then x, y = world:WorldPos(zone, st.x * 100, st.y * 100) end
    local accepted = {}
    for qid in pairs(st.log or {}) do
        if world.quests[qid] then accepted[qid] = true end
    end
    local remaining, done = self:_progress()
    self.done = done
    self.planner:SetState({x = x, y = y, level = st.level or 1, xp = st.xp or 0, accepted = accepted,
        remaining = remaining, nodes = st.nodes, bind = st.bind, hearthIn = st.hearthIn})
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
    for _, tid in ipairs(seq) do
        local task = tasks[tid]
        if not self.done[tid] and not skipQ[task.quest.id] and not skipS[keyOf(task)] then out[#out + 1] = tid end
    end
    return out
end

-- Quests that belong in the path but are not in the given order: class quests, quests of a switch, quests in the
-- log, and with goal "komplett" every quest of the world. In the planner's order (level, prerequisites first).
function Route:_missing(seq)
    local tasks, have = self.world.tasks, {}
    for _, tid in ipairs(seq) do have[tasks[tid].quest.id] = true end
    local input, log = self.input, self.state.log or {}
    -- the start path of the goal, not the saved order: a quest the player took back is missing from the saved order
    local fromStart = {}
    for _, tid in ipairs(self:_fromKeys(self:_startSteps())) do fromStart[tasks[tid].quest.id] = true end
    local out = {}
    for _, quest in ipairs(self.planner:_order()) do
        local qid = quest.id
        if not have[qid] and not (input.skipQuests or {})[qid] then
            local want = input.goal == "komplett" or fromStart[qid] or log[qid] or quest.class_quest or quest.type ~= 0
            -- a quest the start path left out (goal schnell drops slow ones) stays out unless it is in the log
            if fromStart[qid] == nil and self.slow[qid] and not log[qid] then want = false end
            if want then out[#out + 1] = quest end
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
    local seq = self:_filter(self:_fromKeys(self.base))
    seq = self:_insert(seq, self:_missing(seq))
    if not self.planner:Valid(seq) then                       -- a saved order from older data: start again
        self.input.order = nil
        self.base = self:_base()
        seq = self:_insert(self:_filter(self:_fromKeys(self.base)), {})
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
            if not quest or (quest.excl and #quest.excl > 0) then self.rebuild = true end
        end
    end
    local unknown = false
    for qid in pairs(log) do
        if not self.world.quests[qid] and not self.world.skipped[qid] then unknown = true end
    end
    self:_setState()
    local seq = self:_filter(self.seq)
    local before = #seq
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
    local better = planner:Improve(self.seq, passes or 1)
    if planner:Cost(better) <= before - R.SWITCH_SAVING then
        self.seq = better
        self:_describe()
        return true
    end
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

-- Builds steps and offPath from the order and one simulation.
function Route:_describe()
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
    local travel = self:_travelStep(steps)
    if travel and not (self.input.skipSteps or {})[travel.key] then table.insert(steps, 1, travel) end
    self.steps = steps

    -- not in the path
    local inPath = {}
    for _, tid in ipairs(self.seq) do inPath[tasks[tid].quest.id] = true end
    local off = {}
    local skipQ = self.input.skipQuests or {}
    for _, qid in ipairs(world.questIds) do
        if not inPath[qid] and not log[qid] then
            if skipQ[qid] then off[#off + 1] = {quest = qid, code = "skipped"}
            elseif self.slow[qid] then off[#off + 1] = {quest = qid, code = "slow"} end
        end
    end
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
