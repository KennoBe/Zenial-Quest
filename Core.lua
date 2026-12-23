local addonName, NS = ...
-- ZENIAL Quest: saved data, events and the background work. The interface reads NS.Quest (Q) and registers with
-- Q.OnChange; it never calls the planner itself.
--
-- Q.status        "loading" | "planning" | "ready" | "nodata" (no data for the faction) | "nostart" (no start path
--                 for the race, e.g. Skyborne) | "toohigh" (no start path or zone block fits the level) | "error"
-- Q.route         the Route (Logic/Route.lua) once planned: route.steps, route.offPath, route.seconds
-- Q.Steps(), Q.Current(), Q.OffPath()
-- Q.Option(key) / Q.SetOption(key, value)   goal ("schnell" | "komplett"), dungeons, elite, classQuests
-- Q.SkipNow()     leaves out what comes first: only the flight, hearthstone or ship when the way starts with one, else the step
-- Q.SkipWay(step, ship) leaves out the way to the first step: its lead, else the ship as a step of its own; ship = true: the
--                 ship, also when a flight leads to it. The quest and the order stay, the path leads to the step on foot
--                 until it is done
-- Q.SkipQuest(qid), Q.SkipStep(key), Q.Unskip(qid or key), Q.ResetSkips(), Q.IsSkipped(qid, step key or way key)
-- Q.Goals(qid)    the objectives of any quest, in the log or not (see there)
-- Q.OnChange(fn)  fn(reason) after every change of the path or the state ("plan", "update", "improve", "status")
-- Background work runs in a coroutine with at most SLICE_MS per frame; improving waits outside combat.
local Q = {}
NS.Quest = Q
local A = NS.Adapter

Q.SLICE_MS = 4
Q.IMPROVE_PASSES = 2
Q.UPDATE_DELAY = 0.4        -- quest log events come in bursts: read the log once after the last one

local DEFAULTS = {goal = "schnell", dungeons = false, elite = false, classQuests = true}

Q.status = "loading"
local listeners = {}

function Q.OnChange(fn) listeners[#listeners + 1] = fn end
local function notify(reason)
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, reason)
        if not ok and not Q.reported then Q.reported = true; A.Print(tostring(err)) end
    end
end

local function setStatus(status)
    if Q.status ~= status then Q.status = status; notify("status") end
end

-- ------------------------------------------------------------------ saved data
local function initDB()
    if type(ZenialQuestDB) ~= "table" then ZenialQuestDB = {} end
    local db = ZenialQuestDB
    db.settings = type(db.settings) == "table" and db.settings or {}
    for k, v in pairs(DEFAULTS) do
        if db.settings[k] == nil then db.settings[k] = v end
    end
    db.chars = type(db.chars) == "table" and db.chars or {}
    db.ui = type(db.ui) == "table" and db.ui or {}
    db.counts = type(db.counts) == "table" and db.counts or {}
    local key = A.CharacterKey()
    local char = type(db.chars[key]) == "table" and db.chars[key] or {}
    db.chars[key] = char
    char.skipQuests = type(char.skipQuests) == "table" and char.skipQuests or {}
    char.skipSteps = type(char.skipSteps) == "table" and char.skipSteps or {}
    for key in pairs(char.skipSteps) do                 -- before 0.4.0 a left-out ship was a step and never came back
        if type(key) == "string" and string.find(key, "^travel:") then char.skipSteps[key] = nil end
    end
    char.skipWays = type(char.skipWays) == "table" and char.skipWays or {}
    char.nodes = type(char.nodes) == "table" and char.nodes or {}
    Q.db, Q.char = db, char
end

function Q.Option(key) return Q.db and Q.db.settings[key] end

-- The saved order belongs to one goal, one set of switches and one data revision.
local function orderTag(data, section)
    local s = Q.db.settings
    return table.concat({tostring(s.goal), tostring(s.dungeons), tostring(s.elite), tostring(s.classQuests),
        tostring(data and data.revision), tostring(section and section.key)}, "|")
end

-- ------------------------------------------------------------------ state of the game
local function readState(extraCompleted)
    local p = A.Player()
    local mapID, x, y = A.Position()
    local completed = A.Completed()
    for qid in pairs(extraCompleted or {}) do completed[qid] = true end
    local log, used = A.Log()
    for qid in pairs(completed) do log[qid] = nil end
    -- the hearthstone counts only when the character has it and the inn it is bound to is known
    local hearthIn = Q.char.bind and A.HearthIn() or nil
    return {level = p.level, xp = p.xp, mapID = mapID, x = x, y = y, completed = completed, log = log,
        logUsed = used, logMax = A.LogMax(), nodes = Q.char.nodes, bind = hearthIn and Q.char.bind or nil, hearthIn = hearthIn,
        inside = A.Instance() == "party"}, p
end

-- How many an objective asks for, where the data set does not say it: the log tells it, and the next plan of any
-- character of the account uses it. db.counts["<quest>:<objective>"] = number.
local function learnCounts(data, log)
    for qid, entry in pairs(log) do
        local rec = data and data.quests[qid]
        local list = rec and rec.o
        if list and #list > 0 and #list == #entry.objectives then
            for i, o in ipairs(list) do
                local need = entry.objectives[i].need
                if not o.c and need and need > 0 then Q.db.counts[qid .. ":" .. i] = need end
            end
        end
    end
end

-- ------------------------------------------------------------------ background work
-- Improving in the background stops after this much work per plan: the paths come improved from the build, the game only
-- smooths what was put in. Lua milliseconds, spread over many frames.
Q.IMPROVE_BUDGET = 8000
Q.IMPROVE_SLICE_MS = 2
Q.ERROR_PAUSE = 10          -- seconds before the next event tries again after an error
local job, jobKind, wanted
local improveSpent, errorAt = 0, nil
local sliceStart = 0
local function slice()
    if A.Clock() - sliceStart >= (jobKind == "improve" and Q.IMPROVE_SLICE_MS or Q.SLICE_MS) then coroutine.yield() end
end

local runner = CreateFrame("Frame")
local function start(kind, fn)
    job, jobKind = coroutine.create(fn), kind
    runner:Show()
end

-- Asks for work; a full plan replaces a pending update, both replace an improvement.
local RANK = {improve = 1, update = 2, plan = 3}
local function want(kind)
    if not wanted or RANK[kind] > RANK[wanted] then wanted = kind end
    runner:Show()
end
Q.Want = want

local turnedIn = {}           -- turned in this session, before GetAllCompletedQuestIDs knows it

-- One section planned; nil when no section fits.
-- The class for the choice of quests (0 without class quests).
local function questClass(p)
    return Q.db.settings.classQuests == false and 0 or p.class
end

-- A character who came to the addon late leaves the start path when a zone block brings the levels sooner. The answer is
-- kept per character (until "automatic" is chosen anew); while it is no, the question comes back with the next level.
local leaveAsked
local function leftStart() return Q.char.leftStart == true and Q.db.settings.goal ~= "komplett" end
local function askLeaveStart(state, p, closed)
    local s = Q.db.settings
    if s.goal == "komplett" or Q.char.leftStart or Q.char.pinnedSection or leaveAsked == state.level then return end
    leaveAsked = state.level
    Q.char.leftStart = NS.Route.LeaveStart({faction = p.faction, race = p.race, class = p.class, goal = s.goal, state = state,
        dungeons = s.dungeons, elite = s.elite, classQuests = s.classQuests, skipQuests = Q.char.skipQuests,
        skipSteps = Q.char.skipSteps, counts = Q.db.counts, closed = closed, yield = slice}) or nil
end

local function planSection(state, p, data, closed, last)
    local s = Q.db.settings
    if not last then askLeaveStart(state, p, closed) end
    local section = last or NS.Route.FindSection({faction = p.faction, race = p.race, class = questClass(p), goal = s.goal, state = state,
        current = Q.char.section, pinned = Q.char.pinnedSection, closed = closed, leaveStart = leftStart()})
    if section and Q.char.pinnedSection and section.key ~= Q.char.pinnedSection then
        Q.char.pinnedSection = nil                  -- the chosen block is done or no longer fits the level
    end
    if not section then return nil end
    -- while a path is shown it stays until the new one is there
    if not (Q.route and Q.status == "ready") then setStatus("planning") end
    local tag = orderTag(data, section)
    local route = NS.Route.New({faction = p.faction, race = p.race, class = p.class, goal = s.goal, section = section,
        dungeons = s.dungeons, elite = s.elite, classQuests = s.classQuests,
        skipQuests = Q.char.skipQuests, skipSteps = Q.char.skipSteps, skipWays = Q.char.skipWays,
        counts = Q.db.counts,
        order = Q.char.orderTag == tag and Q.char.order or nil, yield = slice, state = state})
    route:Plan()
    return route, tag
end

-- Quests that will not come: they keep no section open. The left-out ones with what needs them (Route.Closed) and those of
-- the sections found empty. Plan and
-- update must ask with the same set, else they choose different sections and every event plans anew.
local empty = {}
local function closedQuests(state, p)
    local out = NS.Route.Closed({faction = p.faction, state = state, skipQuests = Q.char.skipQuests, skipSteps = Q.char.skipSteps})
    for qid in pairs(empty) do out[qid] = true end
    return out
end

local SECTION_TRIES = 6
local function planJob()
    local state, p = readState(turnedIn)
    local data = p.faction and NS.Data and NS.Data[p.faction]
    if not data then setStatus("nodata"); return end
    empty = {}
    learnCounts(data, state.log)
    local route, tag
    for _ = 1, SECTION_TRIES do
        local found, foundTag = planSection(state, p, data, closedQuests(state, p))
        if not found then break end
        route, tag = found, foundTag
        if #route.steps > 0 or #route.deferred > 0 then break end     -- deferred: the accepts wait for a place in the log
        if string.find(route.section.key, "@", 1, true) then
            Q.char.section = string.gsub(route.section.key, "@%d+$", "")
            Q.char.pinnedSection = nil              -- the one zone chosen is done: the block goes on with its others
        else
            -- open quests, but none of them can come (left out, struck by the world): on to the next section
            for _, key in ipairs(route.section.steps or {}) do
                local qid = NS.Route.ParseKey(key)
                if qid then empty[qid] = true end
            end
        end
    end
    if not route then                               -- nothing open anywhere: the last block, with an empty path
        local last = NS.Route.LastSection({faction = p.faction, race = p.race, goal = Q.db.settings.goal})
        if last then route, tag = planSection(state, p, data, nil, last) end
    end
    if not route then
        Q.route = nil
        setStatus(NS.Route.FindStart(p.faction, p.race) and "toohigh" or "nostart")
        return
    end
    Q.route = route
    Q.char.section = route.section.key
    Q.char.order, Q.char.orderTag = route:Keys(), tag
    Q.improved, improveSpent = false, 0
    Q.emptyPlan = #route.steps == 0
    setStatus("ready")
    notify("plan")
end

local offTheWay = false       -- the character left the way to the next step (watchWay below)

local function updateJob()
    local reconsider = offTheWay
    offTheWay = false
    if not Q.route then return planJob() end
    local state, p = readState(turnedIn)
    -- another start path or zone block fits now (level up, the block is done, another zone): plan anew
    local closed = closedQuests(state, p)
    local section = NS.Route.FindSection({faction = p.faction, race = p.race, class = questClass(p),
        goal = Q.db.settings.goal, state = state, current = Q.route.section and Q.route.section.key, pinned = Q.char.pinnedSection, closed = closed,
        leaveStart = leftStart()}) or (Q.route.section and Q.route.section.last and Q.route.section) or nil
    -- after an empty plan "no section" is no news: only another section or a step (a quest in the log) is
    if not (Q.emptyPlan and not section)
        and (not section or not Q.route.section or section.key ~= Q.route.section.key) then return planJob() end
    learnCounts(NS.Data[p.faction], state.log)
    Q.route:Update(state)
    if #Q.route.steps == 0 and not Q.emptyPlan then return planJob() end
    if #Q.route.steps > 0 then Q.emptyPlan = false end
    Q.char.order = Q.route:Keys()
    notify("update")
    if Q.route.rebuild then
        want("plan")
    elseif reconsider and Q.route:Reconsider() then
        Q.char.order = Q.route:Keys()
        notify("improve")
    end
    -- a new level on the start path: whether a zone block is better now, as a new plan would ask
    if not Q.route.rebuild and Q.route.section.kind == "start" then
        askLeaveStart(state, p, closed)
        if leftStart() then return planJob() end
    end
end

local function improveJob()
    if not Q.route or Q.improved then return end
    local better
    if improveSpent >= Q.IMPROVE_BUDGET then better = Q.route:TakeBetter()     -- the budget is gone: what was found so far
    else better = Q.route:Improve(Q.IMPROVE_PASSES) end
    if better then
        Q.char.order = Q.route:Keys()
        notify("improve")
    end
    Q.improved = true
end

local JOBS = {plan = planJob, update = updateJob, improve = improveJob}

runner:Hide()
runner:SetScript("OnUpdate", function(self)
    if not job then
        if not wanted then
            if Q.route and not Q.improved and Q.status == "ready" and not A.Combat() then
                wanted = "improve"
            else
                self:Hide()
                return
            end
        end
        if errorAt and wanted ~= "plan" then wanted = "plan" end   -- after an error the path starts from scratch
        if wanted == "improve" and A.Combat() then return end
        local kind = wanted
        wanted = nil
        start(kind, JOBS[kind])
    end
    if jobKind == "improve" and wanted then                     -- the path has to follow the game first; what the
        job = nil                                               -- improvement found so far goes in with the update
        return
    end
    if jobKind == "improve" and A.Combat() then return end      -- waits for the end of the fight
    sliceStart = A.Clock()
    local ok, err = coroutine.resume(job)
    if jobKind == "improve" then
        local before = improveSpent
        improveSpent = improveSpent + (A.Clock() - sliceStart)
        if ok and before < Q.IMPROVE_BUDGET and improveSpent >= Q.IMPROVE_BUDGET and coroutine.status(job) ~= "dead" then
            job = nil                                           -- the next job only takes over the result
            return
        end
    end
    if not ok then
        job = nil
        errorAt = A.Now()
        setStatus("error")
        if not Q.reported then Q.reported = true; A.Print(tostring(err)) end
        return
    end
    if coroutine.status(job) == "dead" and jobKind ~= "improve" then errorAt = nil end
    if coroutine.status(job) == "dead" then job = nil end      -- a request that came meanwhile runs next frame
end)

-- ------------------------------------------------------------------ queries
function Q.Steps() return Q.route and Q.route.steps or {} end
function Q.Current() return Q.route and Q.route.steps[1] or nil end
function Q.OffPath() return Q.route and Q.route.offPath or {} end
function Q.Data()
    local p = A.Player()
    return p.faction and NS.Data and NS.Data[p.faction] or nil
end

-- The objectives of a quest, from the log when it is there, else from the data set: a list of
--   {index, act, target = {"n" | "o" | "i", id}, useItem, done, need, finished, accepted}
-- index     place in the list (the step key of it is "<qid>O<index>")
-- act       "kill" | "collect" | "useitem" (useItem = item id) | "use" | "talk" | "explore"; nil when nothing says it
--           (reputation, a spell, an objective only the log knows)
-- done      0 for a quest that is not accepted; need is nil when no source knows the number
-- Empty list: a quest without objectives (accept and turn in), or one nobody knows.
local LOG_ACT = {item = "collect", object = "use", event = "explore"}
function Q.Goals(qid)
    local data = Q.Data()
    local rec = data and data.quests[qid]
    local accepted, list, out = A.InLog(qid), rec and rec.o or {}, {}
    local log = accepted and A.QuestObjectives(qid) or {}
    -- the game's list and that of the data belong together when they are equally long (as Route objectiveMap)
    local same = #list > 0 and #log == #list
    if #log > 0 and not same then
        for i, o in ipairs(log) do
            out[i] = {index = o.index or i, act = LOG_ACT[o.type], done = o.done, need = o.need > 0 and o.need or nil,
                finished = o.finished, accepted = true}
        end
        return out
    end
    for i, o in ipairs(list) do
        local act, useItem = NS.World.Act(o)
        local goal = {index = i, act = act, target = NS.World.Target(o), useItem = useItem, done = 0,
            need = NS.World.Count(o, Q.db.counts[qid .. ":" .. i]), finished = false, accepted = accepted}
        local now = same and log[i]
        if now then
            goal.done, goal.finished = now.done, now.finished
            if now.need > 0 then goal.need = now.need end
        end
        out[i] = goal
    end
    return out
end

-- ------------------------------------------------------------------ changes by the player
function Q.SetOption(key, value)
    if DEFAULTS[key] == nil or Q.db.settings[key] == value then return end
    Q.db.settings[key] = value
    want("plan")
end

function Q.IsSkipped(what)
    if type(what) == "number" then return Q.char.skipQuests[what] == true end
    return Q.char.skipSteps[what] == true or Q.char.skipWays[what] ~= nil
end

-- Zone blocks to choose from in the step window, and the choice (nil = automatic).
function Q.SectionChoices()
    local state, p = readState(turnedIn)
    if not p.faction then return {} end
    return NS.Route.SectionChoices({faction = p.faction, race = p.race, goal = Q.db.settings.goal, state = state,
        current = Q.char.section, pinned = Q.char.pinnedSection, closed = closedQuests(state, p)})
end
-- Dungeons with quests for the character, to choose a dungeon route in the step window.
function Q.DungeonChoices()
    local state, p = readState(turnedIn)
    if not p.faction then return {} end
    return NS.Route.DungeonChoices({faction = p.faction, race = p.race, class = questClass(p), state = state,
        closed = closedQuests(state, p)})
end
function Q.PinnedSection() return Q.char and Q.char.pinnedSection end
function Q.PinSection(key)
    Q.char.pinnedSection = key
    Q.char.section = nil                        -- "automatic" chooses anew by level and zone
    Q.char.leftStart, leaveAsked = nil, nil
    want("plan")
end

-- The last thing left out in this session can be taken back (one step deep per entry, newest first).
local undo = {}
function Q.CanUndoSkip()
    while #undo > 0 and not Q.IsSkipped(undo[#undo]) do undo[#undo] = nil end     -- brought back another way
    return undo[#undo]
end
function Q.UndoSkip()
    local what = Q.CanUndoSkip()
    if what then undo[#undo] = nil; Q.Unskip(what) end
end

function Q.SkipQuest(qid) Q.char.skipQuests[qid] = true; undo[#undo + 1] = qid; want("plan") end
-- The way to the first step. No new plan: the order stays, only the way is shown anew.
function Q.SkipWay(step, ship)
    if not Q.route or (step and step ~= Q.route.steps[1]) then return false end
    local key, entry = Q.route:LeaveWay(ship)
    if not key then return false end
    Q.char.skipWays[key] = entry
    undo[#undo + 1] = key
    want("update")
    return true
end
function Q.SkipNow()
    local step = Q.Current()
    if not step then return end
    if not Q.SkipWay(step) and step.kind ~= "R" then Q.SkipStep(step.key) end
end
function Q.SkipStep(key)
    if string.find(key, "^travel:") then                -- a ship is a way, not a step of a quest
        local step = Q.Current()
        if step and step.key == key then Q.SkipWay(step, true) end
        return
    end
    local qid, kind = NS.Route.ParseKey(key)
    if kind == "A" or kind == "T" then return Q.SkipQuest(qid) end   -- without accept or turn-in the quest is gone
    Q.char.skipSteps[key] = true
    undo[#undo + 1] = key
    want("plan")
end
function Q.Unskip(what)
    if Q.char.skipWays[what] then
        Q.char.skipWays[what] = nil
        want("update")
        return
    end
    if type(what) == "number" then Q.char.skipQuests[what] = nil else Q.char.skipSteps[what] = nil end
    Q.char.order = nil                                  -- back to the order of the build, where the quest has its place
    want("plan")
end
function Q.ResetSkips()
    Q.char.skipQuests, Q.char.skipSteps, Q.char.skipWays = {}, {}, {}
    Q.char.order = nil
    want("plan")
end

-- ------------------------------------------------------------------ hearthstone
-- The game names the bound place only as text; the inn is the nearest one of the data set at the moment of binding.
local function rememberBind()
    local world = Q.route and Q.route.world
    local mapID, x, y = A.Position()
    if not (world and mapID and x) then return end
    local px, py, continent = world:PosOnMap(mapID, x, y)
    if not px then return end
    local best, bestDist
    for _, inn in ipairs(world.travel.inns) do
        local wx, wy, zone = world:PlacePos(inn[2])
        if wx and world:Continent(zone) == continent then
            local d = (wx - px) ^ 2 + (wy - py) ^ 2
            if not bestDist or d < bestDist then best, bestDist = inn[1], d end
        end
    end
    -- further than 100 yd: not one of the known inns
    Q.char.bind = best and bestDist <= 10000 and best or nil
end

-- ------------------------------------------------------------------ events
local driver = CreateFrame("Frame")
local pendingAt
driver:RegisterEvent("ADDON_LOADED")
driver:RegisterEvent("PLAYER_LOGIN")
for _, e in ipairs({"QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN", "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE",
    "UNIT_QUEST_LOG_CHANGED", "PLAYER_LEVEL_UP", "PLAYER_XP_UPDATE", "ZONE_CHANGED_NEW_AREA", "TAXIMAP_OPENED"}) do
    driver:RegisterEvent(e)
end
pcall(driver.RegisterEvent, driver, "HEARTHSTONE_BOUND")
driver:SetScript("OnEvent", function(_, event, arg)
    if event == "ADDON_LOADED" then
        if arg == addonName then initDB() end
        return
    end
    if not Q.db then return end
    if event == "PLAYER_LOGIN" then
        want("plan")
    elseif event == "TAXIMAP_OPENED" then
        local known = A.KnownTaxiNodes()
        if known then
            local new = false
            for node in pairs(known) do
                if not Q.char.nodes[node] then Q.char.nodes[node] = true; new = true end
            end
            if new then pendingAt = A.Now() end
        end
    elseif event == "HEARTHSTONE_BOUND" then
        rememberBind()
        if Q.status == "ready" then pendingAt = A.Now() end
    elseif event == "UNIT_QUEST_LOG_CHANGED" and arg ~= "player" then
        return
    else
        if event == "QUEST_TURNED_IN" and type(arg) == "number" then turnedIn[arg] = true end
        if Q.status ~= "loading" then pendingAt = A.Now() end
    end
end)

-- The way to the next step: when the character has moved clearly away from it (or used the hearthstone), the times are
-- wrong. Then the state is read again and near tasks may come first (Route:Reconsider, only for a real saving). Small
-- movements and roaming in the area of the step do not count.
Q.WATCH_EVERY = 2           -- seconds between two looks
Q.OFF_WAY_YARDS = 150       -- further from the goal than the nearest point reached so far
Q.OFF_WAY_PAUSE = 10        -- seconds between two reactions
local watchAt, reactedAt, watched, nearest, flying = 0, -100, nil, nil, false
local function watchWay(now)
    if now - watchAt < Q.WATCH_EVERY then return end
    watchAt = now
    if Q.status ~= "ready" or not Q.route then return end
    if A.OnTaxi() then flying = true; return end
    if flying then                                              -- landed
        flying, watched = false, nil
        pendingAt = pendingAt or now
        return
    end
    local step = Q.route.steps[1]
    local lead = step and step.lead
    local site = lead and lead.site or (step and step.site)
    if job or pendingAt or not (site and site.x) or A.Combat() or A.Instance() then return end
    if lead and lead.kind == "H" and (A.HearthIn() or 0) > 0 and now - reactedAt >= Q.OFF_WAY_PAUSE then
        reactedAt = now
        pendingAt = now
        return
    end
    local mapID, x, y = A.Position()
    local world = Q.route.world
    local px, py, continent = world:PosOnMap(mapID, x, y)
    if not px or continent ~= world:Continent(site.zone) then watched = nil; return end
    local dist = math.sqrt((px - site.x) ^ 2 + (py - site.y) ^ 2)
    local key = step.key .. ":" .. math.floor(site.x) .. ":" .. math.floor(site.y)
    if watched ~= key then watched, nearest = key, dist end
    nearest = math.min(nearest, dist)
    if dist > nearest + Q.OFF_WAY_YARDS + (site.spread or 0) and now - reactedAt >= Q.OFF_WAY_PAUSE then
        nearest, reactedAt = dist, now
        offTheWay = true
        want("update")
    end
end

-- the update after a burst of events; in the air it waits for the landing
driver:SetScript("OnUpdate", function()
    local now = A.Now()
    if pendingAt and now - pendingAt >= Q.UPDATE_DELAY and not (errorAt and now - errorAt < Q.ERROR_PAUSE) and not A.OnTaxi() then
        pendingAt = nil
        want("update")
    end
    if Q.char then watchWay(now) end
end)

SLASH_ZENIALQUEST1 = "/zq"
SlashCmdList.ZENIALQUEST = function()
    if NS.UI and NS.UI.TogglePath then NS.UI.TogglePath() end
end
