local _, NS = ...
-- ZENIAL Quest: simulator and route planner. Pure logic, no client calls. Port of prototype/zq_plan.py: same constants,
-- same formulas, same search (build, reinsert, improve, prune).
--
-- Use:  local planner = NS.Planner.New(world, {startLevel = 1, seed = 1, yield = coroutine.yield})
--       local seq = planner:Build()                      -- list of task ids (world.tasks index, 1-based)
--       seq = planner:Improve(seq, 8)                    -- passes, stops early when a pass gains less than 5 s
--       seq = planner:Prune(seq, 1.2)                    -- mode "schnell": drops quests slower than grinding (old; the
--                                                        -- offline tools use Select, nothing in the game calls either)
--       seq = planner:Select(seq, 19.0)                  -- mode "schnell", offline: quests are optional, goal = time to level 19
--       local secs, level, xp, grind = planner:Simulate(seq, nil, trace, chosen)
-- The route is an array of task ids. Simulate walks it with the character model and returns seconds, level as a
-- float (level + progress), total XP and grind seconds. trace (optional array) receives one table per event with the
-- field e = "travel", "hearth", "flightpoint", "bind", "grind", "dungeon", "accept", "objective", "turnin", "level",
-- "done_on_the_way" plus t, task, site, level (as in the prototype). chosen (optional table) receives task id -> site.
-- Task and site numbers are those of the World (1-based, see World.lua).
--
-- Live state (the game): opts.live = true adds one site for the character. planner:SetState{x, y, level, xp,
-- continent = the continent of x, y (optional), accepted = {[quest id] = true}, remaining = {[task id] = units left}, nodes = {[flight node id] = true},
-- bind = inn npc id or nil, hearthIn = seconds until the hearthstone is ready} then makes every simulation start
-- there instead of at world.startSite with level startLevel and an empty log. Without SetState nothing changes.
--
-- The game (Route.lua) also sets opts.game: the ways are then those the character really has. From where he stands every
-- known flight point of the continent, the bound inn and the ships and zeppelins count (not only those of this world,
-- Planner:_fromHere), a way to the other continent costs what Planner.Crossing says, and kills for a missing level are
-- done at a real place (opts.grindSites, World:GrindSites) with the way there and on from it. SetState also takes
-- logUsed and logMax (places of the quest log). Without opts.game everything is as in the prototype (offline tools).
-- planner:SetView({foot = true, noKills = {[level] = true}}) changes the simulations until SetView(nil): the first way from
-- where the character stands goes on foot (a ship stays a ship), the kills for these levels are left out: the character
-- keeps the level he has, and a quest he cannot accept with it yet leaves the event "missing" (level = what it asks for).
-- The Route shows the steps with it and orders them without it, so leaving out a flight or kills does not change the order.
--
-- Time slices: the addon may compute only a few milliseconds per frame. opts.yield (optional) is called after every
-- opts.yieldEvery-th simulation (default 1) and inside the neighbour search of New; the addon calls coroutine.yield()
-- in it and resumes the coroutine next frame. A slice is therefore at most one simulation (plus the work between two
-- simulations). Without opts.yield everything runs in one go. The planner keeps no global state.
--
-- Difference to the prototype: Python uses random.Random(seed).shuffle, here a small own generator (Park-Miller,
-- arithmetic only, no math.random, so the game's random state stays untouched) with Fisher-Yates. The order of
-- reinsert and the move order therefore differs and Improve results can differ from the prototype. Ties that Python
-- breaks by dict or set order are broken by ascending id.
local P = {}
NS.Planner = P

P.RUN_SPEED = 7.0            -- yards per second on foot
P.DETOUR = 1.2               -- straight line to real path
P.TALK_SECS = 5.0            -- accept or turn in
P.INTERACT_SECS = 6.0        -- open an object, use an item
P.FLIGHT_OVERHEAD = 20.0
P.HEARTH_CAST = 15.0
P.HEARTH_COOLDOWN = 3600.0
P.HEARTH_MIN_SAVING = 180.0
P.RESPAWN_SECS = 300.0
P.MAX_MOB_ABOVE = 2          -- objectives with creatures more than this above the character wait
P.DUNGEON_SECS = 45 * 60.0   -- one run including finding the group
P.DUNGEON_KILLS = 70
P.LOG_LIMIT = 20
P.HUB_RADIUS = 300.0         -- a task this close to an inn counts for the hearthstone choice
P.SERVICE_RADIUS = 130.0     -- passing this close to a flight master learns the point
P.CONTINENT_SECS = 900.0     -- from one continent to the other (zeppelin or ship with the wait); a dungeon route may
                             -- have quest givers on both, the world coordinates of two continents do not compare

local RUN_SPEED, DETOUR, TALK_SECS, INTERACT_SECS = P.RUN_SPEED, P.DETOUR, P.TALK_SECS, P.INTERACT_SECS
local FLIGHT_OVERHEAD, HEARTH_CAST, HEARTH_COOLDOWN = P.FLIGHT_OVERHEAD, P.HEARTH_CAST, P.HEARTH_COOLDOWN
local HEARTH_MIN_SAVING, RESPAWN_SECS, MAX_MOB_ABOVE = P.HEARTH_MIN_SAVING, P.RESPAWN_SECS, P.MAX_MOB_ABOVE
local DUNGEON_SECS, DUNGEON_KILLS, LOG_LIMIT = P.DUNGEON_SECS, P.DUNGEON_KILLS, P.LOG_LIMIT
local HUB_RADIUS, SERVICE_RADIUS = P.HUB_RADIUS, P.SERVICE_RADIUS
P.GRIND_LOOKBACK = 12        -- display only: a level gap is assigned to a creature step at most this many steps back
local GRIND_LOOKBACK = P.GRIND_LOOKBACK

local floor, ceil, sqrt, min, max = math.floor, math.ceil, math.sqrt, math.min, math.max

local function hypot(dx, dy) return sqrt(dx * dx + dy * dy) end

-- ------------------------------------------------------------------ formulas
local function mobXp(mobLevel, level)
    if mobLevel <= 0 then return 0.0 end
    local base = mobLevel * 5.0 + 45.0
    if mobLevel >= level then
        return base * (1.0 + 0.05 * min(mobLevel - level, 4))
    end
    local gray = 0
    if level > 5 then gray = level - floor(level / 10) - 5 end
    if mobLevel <= gray then return 0.0 end
    local zd
    if level < 8 then zd = 5 elseif level < 10 then zd = 6 elseif level < 12 then zd = 7
    elseif level < 16 then zd = 8 elseif level < 20 then zd = 9 else zd = 11 end
    return max(0.0, base * (1.0 - (level - mobLevel) / zd))
end
P.MobXp = mobXp

local QUEST_XP_FACTOR = {[6] = 0.8, [7] = 0.6, [8] = 0.4, [9] = 0.2}
local function questXp(xp, questLevel, level)
    local d = level - questLevel
    if d <= 5 then return xp end
    return xp * (QUEST_XP_FACTOR[d] or 0.1)
end
P.QuestXp = questXp

local function fightSecs(mobLevel, level, elite)
    local d = max(-6.0, min(5.0, mobLevel - level))
    local t = (9.0 + 0.8 * mobLevel) * 1.17 ^ d
    if elite then t = t * 3.5 end
    return t * 1.3 + 3.0       -- downtime between fights, looting
end
P.FightSecs = fightSecs

local function fmtTime(secs)
    secs = floor(secs + 0.5)
    local h, m = floor(secs / 3600), floor(secs % 3600 / 60)
    if h > 0 then return string.format("%d:%02d h", h, m) end
    if secs >= 60 then return string.format("%d min", max(1, m)) end
    return string.format("%d s", secs)
end
P.FmtTime = fmtTime

-- Small deterministic generator (Park-Miller, state < 2^31, products stay below 2^53).
local function newRng(seed)
    local state = floor(math.abs(seed or 1)) % 2147483647
    if state == 0 then state = 1 end
    local function nextInt()
        state = (state * 16807) % 2147483647
        return state
    end
    nextInt(); nextInt()
    return nextInt
end

-- Fisher-Yates in place.
local function shuffle(list, nextInt)
    for i = #list, 2, -1 do
        local j = nextInt() % i + 1
        list[i], list[j] = list[j], list[i]
    end
end

local function copyRange(list, from, to, out)
    out = out or {}
    for i = from, to do out[#out + 1] = list[i] end
    return out
end

-- seq with `values` inserted after its first g elements.
local function insertAt(seq, g, values)
    local out = copyRange(seq, 1, g)
    for _, v in ipairs(values) do out[#out + 1] = v end
    return copyRange(seq, g + 1, #seq, out)
end

local function sortedKeys(set)
    local out = {}
    for k in pairs(set) do out[#out + 1] = k end
    table.sort(out)
    return out
end

local Planner = {}
Planner.__index = Planner
P.Planner = Planner

function P.New(world, opts)
    opts = opts or {}
    local self = setmetatable({}, Planner)
    self.w = world
    self.tasks, self.sites = world.tasks, world.sites
    self.nextInt = newRng(opts.seed or 1)
    self.startLevel = opts.startLevel or 1
    self.yieldFn = opts.yield
    self.yieldEvery = opts.yieldEvery or 1
    self.simCount = 0
    self.bindForReturns = opts.bindForReturns and true or false
    self.game = opts.game and opts.live and true or false
    self.grindSites = opts.grindSites or {}
    self.nets, self.fromHere, self.crossings = {}, {}, {}   -- see SetState
    self.services = world:Services()                        -- adds the service sites
    local sites = self.sites
    if opts.live then                                       -- the character's own site, moved by SetState
        local first = sites[world.startSite]
        sites[#sites + 1] = {idx = #sites + 1, x = first.x, y = first.y, zone = first.zone, zx = first.zx,
            zy = first.zy, label = "", kind = "player", ref = nil, dungeon = 0, comp = {}, n = 1, spread = 0,
            level = 0, elite = false}
        self.playerSite = #sites
    end
    local nSites = #sites
    self.sx, self.sy, self.sc = {}, {}, {}
    local zones = world.data and world.data.zones or {}
    for i = 1, nSites do
        self.sx[i], self.sy[i] = sites[i].x, sites[i].y
        local zone = zones[sites[i].zone]
        self.sc[i] = zone and zone.c
    end
    self.flights, self.inns = {}, {}
    for _, s in ipairs(self.services) do
        if s.kind == "flight" then self.flights[#self.flights + 1] = s end
        if s.kind == "inn" then self.inns[#self.inns + 1] = s end
    end
    local nodes = {}
    for i, f in ipairs(self.flights) do nodes[i] = f.node end
    local direct = world:FlightSeconds(nodes)
    local nf = #self.flights
    self.fdirect = {}
    for a = 1, nf do
        local row = {}
        for b = 1, nf do
            local from = direct[nodes[a]]
            row[b] = from and from[nodes[b]] or nil
        end
        self.fdirect[a] = row
    end
    self.pow2 = {}
    for k = 1, nf do self.pow2[k] = 2 ^ (k - 1) end
    self._fcache = {}
    self.s2f = {}
    for i = 1, nSites do
        local row = {}
        for k = 1, nf do row[k] = self:_run(i, self.flights[k].site) end
        self.s2f[i] = row
    end
    self.siteFlight = {}                                    -- list of flight points learned at a site
    self.siteInn = {}                                       -- 0 = none
    for i = 1, nSites do
        local list = {}
        for k = 1, nf do
            if self.s2f[i][k] * RUN_SPEED / DETOUR <= SERVICE_RADIUS then list[#list + 1] = k end
        end
        self.siteFlight[i] = list
        self.siteInn[i] = 0
        for k, inn in ipairs(self.inns) do
            if self.sc[i] == self.sc[inn.site]
                and hypot(self.sx[i] - self.sx[inn.site], self.sy[i] - self.sy[inn.site]) <= HUB_RADIUS then
                self.siteInn[i] = k
            end
        end
    end
    self.taskInn = {}
    for i, t in ipairs(self.tasks) do
        self.taskInn[i] = (#t.sites == 0) and 0 or self.siteInn[t.sites[1]]
    end
    self.keyTasks = {}
    for _, t in ipairs(self.tasks) do
        for key in pairs(t.yields) do
            local list = self.keyTasks[key]
            if not list then list = {}; self.keyTasks[key] = list end
            list[#list + 1] = t
        end
    end
    self.xpNeed = world.xpForLevel
    self.startPos = world.startSite
    self:_neighbours()
    self:Relinked()
    return self
end

-- Everything that has to come before or after a task, direct or through other tasks. Again when the links of the world
-- have changed (World:Satisfy).
function Planner:Relinked()
    self.before, self.after = {}, {}
    for i = 1, #self.tasks do
        self.before[i] = self:_closure(i, "preds")
        self.after[i] = self:_closure(i, "succs")
    end
end

-- Calls opts.yield after every yieldEvery-th unit of work.
function Planner:_tick()
    if self.yieldFn then
        self.simCount = self.simCount + 1
        if self.simCount >= self.yieldEvery then
            self.simCount = 0
            self.yieldFn()
        end
    end
end

function Planner:_closure(tid, attr)
    local seen, stack = {}, {tid}
    while #stack > 0 do
        local cur = table.remove(stack)
        for _, other in ipairs(self.tasks[cur][attr]) do
            if not seen[other] then
                seen[other] = true
                stack[#stack + 1] = other
            end
        end
    end
    return seen
end

-- ------------------------------------------------------------------ geometry
function Planner:_run(a, b)
    local dx, dy = self.sx[a] - self.sx[b], self.sy[a] - self.sy[b]
    local ca, cb = self.sc[a], self.sc[b]
    if ca ~= nil and cb ~= nil and ca ~= cb then return P.CONTINENT_SECS end
    return sqrt(dx * dx + dy * dy) * DETOUR / RUN_SPEED
end

-- Cached per set of known flight points: {m = shortest times, n = how many points}.
function Planner:_flightInfo(mask)
    local info = self._fcache[mask]
    if not info then
        local n = #self.flights
        local known = {}
        local count = 0
        for k = 1, n do
            if floor(mask / self.pow2[k]) % 2 == 1 then known[#known + 1] = k; count = count + 1 end
        end
        local m = {}
        for a = 1, n do m[a] = {} end
        for _, a in ipairs(known) do
            for _, b in ipairs(known) do
                m[a][b] = (a == b) and 0.0 or self.fdirect[a][b]
            end
        end
        for _, k in ipairs(known) do
            for _, a in ipairs(known) do
                local mak = m[a][k]
                if mak ~= nil then
                    for _, b in ipairs(known) do
                        local mkb = m[k][b]
                        if mkb ~= nil and (m[a][b] == nil or mak + mkb < m[a][b]) then
                            m[a][b] = mak + mkb
                        end
                    end
                end
            end
        end
        info = {m = m, count = count, known = known}
        self._fcache[mask] = info
    end
    return info
end

-- Seconds and flight pair ({i, j} or nil) from site a to site b with the known flight points.
function Planner:Travel(a, b, mask)
    local run = self:_run(a, b)
    if run < 150.0 or mask == 0 then return run, nil end
    local info = self:_flightInfo(mask)
    if info.count <= 1 then return run, nil end
    local best, how = run, nil
    local m = info.m
    local sa, sb = self.s2f[a], self.s2f[b]
    for _, i in ipairs(info.known) do
        local sai = sa[i]
        if sai < best then
            local row = m[i]
            for _, j in ipairs(info.known) do
                local rj = row[j]
                if i ~= j and rj ~= nil then
                    local c = sai + rj + sb[j] + FLIGHT_OVERHEAD
                    if c < best then best, how = c, {i, j} end
                end
            end
        end
    end
    return best, how
end

-- ------------------------------------------------------------------ ways in the game (opts.game)
-- A way that is not one of Travel's: {way = true, flight = {from, to} (flight masters) or nil, hearth = inn or nil,
-- saved = seconds the hearthstone saves, cross = what Planner.Crossing returned or nil}.
-- Seconds and way from a to b with everything the character has.
function Planner:_way(a, b, mask)
    if a == self.playerSite then return self:_fromHere(b) end
    local ca, cb = self.sc[a], self.sc[b]
    if ca ~= nil and cb ~= nil and ca ~= cb then
        local key = a * 100000 + b
        local way = self.crossings[key]
        if not way then
            way = self:_open(self.sx[a], self.sy[a], ca, b)
            self.crossings[key] = way
        end
        return way.secs, way
    end
    return self:Travel(a, b, mask)
end

-- The way from a point to a site by foot, by every known flight point, and with a ship or zeppelin to the other continent.
function Planner:_open(x, y, continent, b)
    local data, bx, by, cb = self.w.data, self.sx[b], self.sy[b], self.sc[b]
    if continent ~= nil and cb ~= nil and continent ~= cb then
        local cross = P.Crossing(data, {x = x, y = y, nodes = self.nodes, nets = self.nets}, continent, cb, bx, by)
        return {way = true, secs = cross.secs + (cross.onward or 0.0), cross = cross, flight = cross.flight}
    end
    local secs, from, to = P.TravelSecs(P.FlightNet(data, self.nodes, continent, self.nets), x, y, bx, by)
    return {way = true, secs = secs, flight = from and {P.FlightRecord(data, from.node), P.FlightRecord(data, to.node)} or nil}
end

-- How the steps are shown (see the header); nil: as they are planned.
function Planner:SetView(view)
    if self.view == view then return end
    self.view, self.fromHere = view, {}
end

-- From where the character stands on foot, only a ship or zeppelin to the other continent stays.
function Planner:_footWay(b)
    local ps = self.playerSite
    local from, to = self.sc[ps], self.sc[b]
    if from == nil or to == nil or from == to then return {way = true, secs = self:_run(ps, b)} end
    local data = self.w.data
    local cross = P.Crossing(data, {x = self.sx[ps], y = self.sy[ps], nodes = self.nodes,
        nets = {[from] = {list = {}, m = {}}, [to] = P.FlightNet(data, self.nodes, to, self.nets)}}, from, to, self.sx[b], self.sy[b])
    return {way = true, secs = cross.secs + (cross.onward or 0.0), cross = cross}
end

-- From where the character stands: also with the ready hearthstone, wherever the inn is.
function Planner:_fromHere(b)
    local way = self.fromHere[b]
    if not way and self.view and self.view.foot then
        way = self:_footWay(b)
        self.fromHere[b] = way
    end
    if not way then
        local ps, st = self.playerSite, self.state
        way = self:_open(self.sx[ps], self.sy[ps], self.sc[ps], b)
        local inn = st.bindNpc and st.hsReady <= 0 and P.InnRecord(self.w.data, st.bindNpc)
        if inn then
            local alt = self:_open(inn.x, inn.y, inn.continent, b)
            if HEARTH_CAST + alt.secs < way.secs - HEARTH_MIN_SAVING then
                alt.secs = HEARTH_CAST + alt.secs
                alt.hearth, alt.saved = inn, way.secs - alt.secs
                way = alt
            end
        end
        self.fromHere[b] = way
    end
    return way.secs, way
end

-- Seconds and kills at a creature site from (level, xp) to `need`: the experience of its creatures, with the wait for new
-- ones where there are few.
function Planner:_killSecs(site, level, xp, need)
    local secs, kills, gained = 0.0, 0.0, 0.0
    while level < need do
        local left = (self.xpNeed[level] or 1e9) - xp
        local each = mobXp(site.level, level)
        if each <= 0 then return nil end
        local per, count = fightSecs(site.level, level) + 8.0, left / each
        secs = secs + count * per
        local over = min(count, max(0.0, kills + count - site.n))
        secs = secs + over * max(0.0, RESPAWN_SECS / max(1, site.n) - per)
        kills, gained = kills + count, gained + left
        level, xp = level + 1, 0.0
    end
    return secs, kills, gained
end

-- The best place for the kills between a and b: the way there, the kills and the way on together. The level rule is that
-- of _grindPlace. Returns {site, tr, how, secs, kills, xp} or nil (no place fits: a gap).
local SPOTS = 6                                             -- nearest by straight line whose real ways are compared
function Planner:_grindSpot(a, b, mask, level, xp, need)
    local sites, list = self.sites, {}
    for _, s in ipairs(self.grindSites) do
        local site = sites[s]
        if site.level >= need - 2 and site.level <= level + 1 then
            local secs, kills, gained = self:_killSecs(site, level, xp, need)
            if secs then
                local guess = secs + self:_run(a, s) + self:_run(s, b)
                if #list < SPOTS or guess < list[#list].guess then
                    local at = #list + 1
                    while at > 1 and guess < list[at - 1].guess do at = at - 1 end
                    table.insert(list, at, {site = s, guess = guess, secs = secs, kills = kills, xp = gained})
                    list[SPOTS + 1] = nil
                end
            end
        end
    end
    local best, bestCost
    for _, spot in ipairs(list) do
        spot.tr, spot.how = self:_way(a, spot.site, mask)
        local cost = spot.tr + spot.secs + (self:_way(spot.site, b, mask))
        if not bestCost or cost < bestCost then best, bestCost = spot, cost end
    end
    return best
end

-- For every task the k tasks nearest in space (other quests' tasks included).
function Planner:_neighbours(k)
    k = k or 6
    local tasks = self.tasks
    local n = #tasks
    self.near = {}
    local pts = {}
    for a = 1, n do
        local list = {}
        for _, s in ipairs(tasks[a].sites) do list[#list + 1] = {self.sx[s], self.sy[s]} end
        pts[a] = list
    end
    for a = 1, n do
        self.near[a] = {}
        local pa = pts[a]
        if #pa > 0 then
            local ds = {}
            for b = 1, n do
                local pb = pts[b]
                if a ~= b and #pb > 0 then
                    local d
                    for _, p in ipairs(pa) do
                        for _, q in ipairs(pb) do
                            local v = hypot(p[1] - q[1], p[2] - q[2])
                            if d == nil or v < d then d = v end
                        end
                    end
                    ds[#ds + 1] = {d, b}
                end
            end
            table.sort(ds, function(x, y)
                if x[1] ~= y[1] then return x[1] < y[1] end
                return x[2] < y[2]
            end)
            for i = 1, min(k, #ds) do self.near[a][i] = ds[i][2] end
        end
        if self.yieldFn then self.yieldFn() end
    end
end

-- ------------------------------------------------------------------ character model
-- Seconds and XP to reach `target` by killing creatures of the own level.
function Planner:GrindSecs(level, xp, target)
    local secs, gained = 0.0, 0.0
    local xpNeed = self.xpNeed
    while level < target do
        local need = (xpNeed[level] or 1e9) - xp
        local rate = mobXp(level, level) / (fightSecs(level, level) + 8.0)
        secs = secs + need / rate
        gained = gained + need
        level, xp = level + 1, 0.0
    end
    return secs, gained
end

-- Seconds, kill XP and interactions to get `rem` units of the task at this site.
function Planner:Onsite(task, site, level, rem)
    if task.unit == "explore" then return TALK_SECS, 0.0, 0.0 end
    local n = max(1, site.n)
    local got = 0.0
    local vendor = false
    local yields = task.yields
    for _, c in ipairs(site.comp) do
        local y = yields[c.key] or 0.0
        if y ~= 0 and string.sub(c.key, 1, 1) == "v" then vendor = true end
        got = got + c.count * y
    end
    if vendor then return 20.0, 0.0, 0.0 end
    local y = got > 0 and got / n or 0.3
    local count = rem / y
    local move = max(12.0, min(60.0, 1.7 * site.spread / sqrt(n))) / RUN_SPEED
    local per, xp
    if site.level > 0 and task.unit ~= "use" then
        per = fightSecs(site.level, level, site.elite) + move
        xp = count * mobXp(site.level, level) * (site.elite and 2.0 or 1.0)
    else
        per, xp = INTERACT_SECS + move, 0.0
    end
    local secs = count * per
    if count > n then
        secs = secs + (count - n) * max(0.0, RESPAWN_SECS / n - per)
    end
    return secs, xp, count
end

-- Display rule for a level gap: where the extra kills fit. Looks for the last earlier creature step (kill or item
-- objective, history entries {i, task, site, level}) at most GRIND_LOOKBACK steps back, then for the next such step in
-- seq, then for the current place; the creature level of the place must be within toLevel - 2 .. fromLevel + 1
-- (fromLevel = character level when the grind starts, toLevel = the level the step needs), so the creatures still give
-- fair XP at the end of the grind. A wide gap (four levels or more) therefore never fits: it is a gap of the area. If none fits the gap is marked (gap = true, site = current place, no mob or
-- kills): the addon then recommends an area. Returns task id, site index, mob key, kill count, gap.
function Planner:_grindPlace(seq, i, hist, fromLevel, toLevel, secs, curTask, curSite)
    local sites, tasks = self.sites, self.tasks
    local function fits(s)
        local site = sites[s]
        if not site or site.dungeon ~= 0 or site.level <= 0 then return false end
        return site.level >= toLevel - 2 and site.level <= fromLevel + 1 and self:_mobOf(site) ~= nil
    end
    local at, siteIdx
    for h = #hist, 1, -1 do
        local e = hist[h]
        if i - e.i > GRIND_LOOKBACK then break end
        if fits(e.site) then at, siteIdx = e.task, e.site break end
    end
    if not at then
        for j = i + 1, #seq do
            local task = tasks[seq[j]]
            if task.kind == "O" and (task.unit == "kill" or task.unit == "item") then
                for _, s in ipairs(task.sites) do
                    if fits(s) then at, siteIdx = task.id, s break end
                end
                if at then break end
            end
        end
    end
    if not at and curSite and curSite > 0 and fits(curSite) then at, siteIdx = curTask.id, curSite end
    if not at then return curTask.id, curSite, nil, nil, true end
    local site = sites[siteIdx]
    return at, siteIdx, self:_mobOf(site), ceil(secs / fightSecs(site.level, fromLevel, site.elite)), false
end

-- Source key ("n123") with the most spawns at the site; only creatures. nil if there is none.
function Planner:_mobOf(site)
    local best, bestCount
    for _, c in ipairs(site.comp) do
        if string.sub(c.key, 1, 1) == "n" and (bestCount == nil or c.count > bestCount) then
            best, bestCount = c.key, c.count
        end
    end
    return best
end

-- Extra kills for the level gaps of a route: list of {at = task id, site = site id, kills, mob, secs, toLevel, gap, fromLevel}
-- in route order (derived from the grind events of Simulate; time, level and XP are not touched).
function Planner:GrindPlan(seq)
    local trace, list = {}, {}
    self:Simulate(seq, nil, trace)
    for _, ev in ipairs(trace) do
        if ev.e == "grind" then
            list[#list + 1] = {at = ev.at, site = ev.site, kills = ev.kills, mob = ev.mob, secs = ev.secs, toLevel = ev.to,
                gap = ev.gap, fromLevel = ev.fromLevel}
        end
    end
    return list
end

function Planner:NeedLevel(task, site)
    local lvl
    if task.kind == "A" then lvl = task.quest.req else lvl = 1 end
    if site ~= nil and site.level > 0 and (task.unit == "kill" or task.unit == "item") then
        if site.dungeon ~= 0 then
            lvl = max(lvl, floor(site.level) - 3)
        else
            lvl = max(lvl, ceil(site.level) - MAX_MOB_ABOVE - (site.elite and -1 or 0))
        end
    end
    return lvl
end

-- ------------------------------------------------------------------ simulation
-- Walks the route. Returns seconds, level as float, total XP, grind seconds.
-- trace: array that receives one table per event (for the report). chosen: table that receives task id -> site used.
-- Moves the character's site and sets the state every simulation starts from (see the header). Needs opts.live.
function Planner:SetState(st)
    assert(self.playerSite, "SetState needs Planner.New(world, {live = true})")
    local ps = self.playerSite
    local site = self.sites[ps]
    if st.x and st.y then
        if st.continent ~= nil then self.sc[ps] = st.continent end
        site.x, site.y = st.x, st.y
        self.sx[ps], self.sy[ps] = st.x, st.y
        local row = {}
        for k = 1, #self.flights do row[k] = self:_run(ps, self.flights[k].site) end
        self.s2f[ps] = row
        local list = {}
        for k = 1, #self.flights do
            if row[k] * RUN_SPEED / DETOUR <= SERVICE_RADIUS then list[#list + 1] = k end
        end
        self.siteFlight[ps] = list
    end
    local mask = 0
    for k, f in ipairs(self.flights) do
        if st.nodes and st.nodes[f.node] then mask = mask + self.pow2[k] end
    end
    local bind = 0
    for k, inn in ipairs(self.inns) do
        if st.bind and inn.npc == st.bind then bind = k end
    end
    local open = 0
    for _ in pairs(st.accepted or {}) do open = open + 1 end
    open = st.logUsed or open                                -- also the quests in the log that this world does not have
    self.logLimit = st.logMax or LOG_LIMIT
    self.fromHere = {}                                       -- ways from the character: {[site] = way}
    local known, count = st.nodes or {}, 0
    for _ in pairs(known) do count = count + 1 end
    if count ~= self.nodeCount then self.nets, self.crossings, self.nodeCount = {}, {}, count end
    self.nodes = known
    self.startPos = ps
    self.state = {level = st.level or self.startLevel, xp = st.xp or 0.0, accepted = st.accepted or {},
        remaining = st.remaining or {}, mask = mask, bind = bind, hsReady = st.hearthIn or 0.0, open = open,
        bindNpc = st.bind}
end

-- wantState (optional): true makes Simulate return the end state as a fifth value, in the format of SetState (see the
-- header) plus the extras of the report: pos (site), secs, totalXp, open (quests in the log), done (turned in) and
-- shares = {travel, onsite, talk, grind, other} in seconds (they add up to secs). Without it nothing changes.
function Planner:Simulate(seq, limit, trace, chosen, wantState)
    local tasks, sites = self.tasks, self.sites
    local xpNeed = self.xpNeed
    local pos = self.startPos
    local t = 0.0
    local level, xp, totalXp, grind = self.startLevel, 0.0, 0.0, 0.0
    local accepted, done = {}, {}
    local remaining = {}
    local mask = 0
    local bind, hsReady = 0, 0.0
    local lastDungeon, lastDungeonStep = 0, -9
    local openQuests = 0
    local tTravel, tOnsite, tTalk, tOther = 0.0, 0.0, 0.0, 0.0   -- time shares for the end state
    local st = self.state
    if st then
        level, xp = st.level, st.xp
        for q in pairs(st.accepted) do accepted[q] = true end
        for k, v in pairs(st.remaining) do remaining[k] = v end
        mask, bind, hsReady, openQuests = st.mask, st.bind, st.hsReady, st.open
    end
    local n = #seq
    local ninn = #self.inns
    local future = nil
    if ninn > 0 then
        future = {}
        for j = 1, ninn do
            local row = {}
            row[n + 1] = 0
            future[j] = row
        end
        local taskInn = self.taskInn
        for i = n, 1, -1 do
            local k = taskInn[seq[i]]
            for j = 1, ninn do
                future[j][i] = future[j][i + 1] + (j == k and 1 or 0)
            end
        end
        -- a bind pays off only for coming back: count the tasks near the inn from the first later task away from it on,
        -- not those that follow right here (opts.bindForReturns, the game; the prototype counts all of them)
        if self.bindForReturns then
            for j = 1, ninn do
                local row, away = future[j], n + 1
                local back = {}
                back[n + 1] = 0
                for i = n, 1, -1 do
                    if taskInn[seq[i]] ~= j then away = i end
                    back[i] = row[away]
                end
                future[j] = back
            end
        end
    end
    local result
    local hist = trace and {} or nil                        -- creature steps so far (display of the grind place)
    local game, logLimit = self.game, self.logLimit or LOG_LIMIT
    local noKills = self.view and self.view.noKills

    -- Goes to a site: the way (seconds, how) as chosen, or by the hearthstone when that is much faster.
    local function go(to, tr, how)
        local hearthed = type(how) == "table" and how.hearth or nil
        if hearthed then                                    -- from where the character stands: decided in _fromHere
            if trace then trace[#trace + 1] = {e = "hearth", t = t, to = hearthed, saved = how.saved} end
            hsReady = t + HEARTH_COOLDOWN
        elseif bind > 0 and t >= hsReady and not (game and pos == self.playerSite) then
            local inn, onward, alt = self.inns[bind].site, nil, nil
            if game then alt, onward = self:_way(inn, to, mask) else alt = self:_run(inn, to) end
            alt = HEARTH_CAST + alt
            if alt < tr - HEARTH_MIN_SAVING then
                if trace then trace[#trace + 1] = {e = "hearth", t = t, to = self.inns[bind], saved = tr - alt} end
                tr, how = alt, onward
                hsReady = t + HEARTH_COOLDOWN
                pos = inn
            end
        end
        if trace and tr > 1.0 then
            local flight
            if how then flight = how.way and how.flight or (not how.way and {self.flights[how[1]], self.flights[how[2]]}) or nil end
            trace[#trace + 1] = {e = "travel", t = t, secs = tr, from = pos, to = to, flight = flight,
                cross = how and how.cross or nil}
        end
        t = t + tr
        tTravel = tTravel + tr
        pos = to
        for _, k in ipairs(self.siteFlight[to]) do
            if floor(mask / self.pow2[k]) % 2 == 0 then
                mask = mask + self.pow2[k]
                if trace then trace[#trace + 1] = {e = "flightpoint", t = t, who = self.flights[k]} end
            end
        end
    end

    for i = 1, n do
        local task = tasks[seq[i]]
        local quest = task.quest
        local kind = task.kind
        local rem = 0.0
        local skip = false
        if kind == "O" or task.unit == "item" then
            rem = remaining[task.id]
            if rem == nil then rem = task.need end
            if kind == "O" and rem <= 0.01 then
                if trace then trace[#trace + 1] = {e = "done_on_the_way", task = task, t = t, level = level} end
                if chosen then chosen[task.id] = pos end
                skip = true
            end
        end
        if not skip then
            local siteIdx = 0
            local site = nil
            if #task.sites > 0 then
                local nxt = nil
                if i + 1 <= n then nxt = tasks[seq[i + 1]].sites end
                local bc, bs, btr, bhow
                for _, s in ipairs(task.sites) do
                    local tr, how
                    if game then tr, how = self:_way(pos, s, mask) else tr, how = self:Travel(pos, s, mask) end
                    local c = tr
                    if rem > 0 then c = c + (self:Onsite(task, sites[s], level, rem)) end
                    if nxt and #nxt > 0 then
                        local m
                        for _, s2 in ipairs(nxt) do
                            local r = self:_run(s, s2)
                            if m == nil or r < m then m = r end
                        end
                        c = c + 0.6 * m
                    end
                    if bc == nil or c < bc then bc, bs, btr, bhow = c, s, tr, how end
                end
                siteIdx = bs
                site = sites[siteIdx]
                if game then                                -- a missing level: the kills on the way, at the best place
                    local need = self:NeedLevel(task, site)
                    if noKills and noKills[need] then need = min(need, level) end
                    local spot = level < need and self:_grindSpot(pos, siteIdx, mask, level, xp, need)
                    if spot then
                        go(spot.site, spot.tr, spot.how)
                        if trace then
                            trace[#trace + 1] = {e = "grind", t = t, secs = spot.secs, to = need, task = task, at = task.id,
                                site = spot.site, mob = self:_mobOf(sites[spot.site]), kills = ceil(spot.kills),
                                gap = false, fromLevel = level, way = spot.tr}
                        end
                        t = t + spot.secs
                        grind = grind + spot.secs
                        totalXp = totalXp + spot.xp
                        level, xp = need, 0.0
                        btr, bhow = self:_way(pos, siteIdx, mask)
                    end
                end
                go(siteIdx, btr, bhow)
                local k = self.siteInn[siteIdx]
                if k > 0 and k ~= bind and kind ~= "O" then
                    local here = future[k][i]
                    local there = bind > 0 and future[bind][i] or 0
                    if here >= 4 and here > there then
                        bind = k
                        t = t + 20.0
                        tOther = tOther + 20.0
                        if trace then trace[#trace + 1] = {e = "bind", t = t, who = self.inns[k]} end
                    end
                end
            end

            -- level gate (soft): grind up to what the step needs
            local need = self:NeedLevel(task, site)
            if noKills and level < need and noKills[need] then      -- left out: the level stays what it is
                need = level
                if trace and kind == "A" and level < quest.req then
                    trace[#trace + 1] = {e = "missing", t = t, task = task, level = quest.req}
                end
            end
            local spot = game and siteIdx == 0 and level < need and self:_grindSpot(pos, pos, mask, level, xp, need)
            if spot then                                    -- a step without a place of its own
                go(spot.site, spot.tr, spot.how)
                if trace then
                    trace[#trace + 1] = {e = "grind", t = t, secs = spot.secs, to = need, task = task, at = task.id,
                        site = spot.site, mob = self:_mobOf(sites[spot.site]), kills = ceil(spot.kills), gap = false,
                        fromLevel = level, way = spot.tr}
                end
                t = t + spot.secs
                grind = grind + spot.secs
                totalXp = totalXp + spot.xp
                level, xp = need, 0.0
            elseif level < need then
                local secs, gained = self:GrindSecs(level, xp, need)
                if trace then
                    local at, gs, mob, kills, gap = self:_grindPlace(seq, i, hist, level, need, secs, task,
                        siteIdx > 0 and siteIdx or pos)
                    trace[#trace + 1] = {e = "grind", t = t, secs = secs, to = need, task = task,
                        at = at, site = gs, mob = mob, kills = kills, gap = gap, fromLevel = level}
                end
                t = t + secs
                grind = grind + secs
                totalXp = totalXp + gained
                level, xp = need, 0.0
            end

            if hist and kind == "O" and site ~= nil and site.dungeon == 0 and site.level > 0
                and (task.unit == "kill" or task.unit == "item") and self:_mobOf(site) then
                hist[#hist + 1] = {i = i, task = task.id, site = siteIdx, level = level}
            end

            local gained = 0.0
            if site ~= nil and site.dungeon ~= 0 and (kind == "O" or rem > 0) then
                if not (lastDungeon == site.dungeon and lastDungeonStep == i - 1) then
                    t = t + DUNGEON_SECS
                    tOther = tOther + DUNGEON_SECS
                    gained = gained + DUNGEON_KILLS * mobXp(site.level ~= 0 and site.level or level, level) * 2.0 * 0.28
                    if trace then trace[#trace + 1] = {e = "dungeon", t = t, site = site} end
                end
                lastDungeon, lastDungeonStep = site.dungeon, i
                remaining[task.id] = 0.0
                rem = 0.0
            end

            if kind == "A" then
                if rem > 0 then                                 -- quest starts from a dropped item
                    local secs, kxp = self:Onsite(task, site, level, rem)
                    t = t + secs
                    tOnsite = tOnsite + secs
                    gained = gained + kxp
                end
                t = t + TALK_SECS
                tTalk = tTalk + TALK_SECS
                accepted[quest.id] = true
                openQuests = openQuests + 1
                if openQuests > logLimit then t = t + 900.0; tOther = tOther + 900.0 end
                if trace then trace[#trace + 1] = {e = "accept", t = t, task = task, site = site, level = level} end
            elseif kind == "O" then
                if rem > 0 then
                    local secs, kxp, count = self:Onsite(task, site, level, rem)
                    t = t + secs
                    tOnsite = tOnsite + secs
                    gained = gained + kxp
                    remaining[task.id] = 0.0
                    if count > 0 then
                        local nn = max(1, site.n)
                        for _, c in ipairs(site.comp) do
                            local list = self.keyTasks[c.key]
                            if list then
                                for _, other in ipairs(list) do
                                    if other ~= task and other.kind == "O" then
                                        local oq = other.quest.id
                                        if accepted[oq] and not done[oq] then
                                            local left = remaining[other.id]
                                            if left == nil then left = other.need end
                                            if left > 0 then
                                                remaining[other.id] = left - count * c.count / nn * other.yields[c.key]
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                    if trace then
                        trace[#trace + 1] = {e = "objective", t = t, task = task, site = site, secs = secs,
                            count = count, level = level}
                    end
                elseif trace then
                    trace[#trace + 1] = {e = "objective", t = t, task = task, site = site, secs = 0.0,
                        count = 0.0, level = level}
                end
            else
                t = t + TALK_SECS
                tTalk = tTalk + TALK_SECS
                local q = questXp(quest.xp, quest.level, level)
                gained = gained + q
                done[quest.id] = true
                openQuests = openQuests - 1
                if trace then trace[#trace + 1] = {e = "turnin", t = t, task = task, site = site, xp = q, level = level} end
            end

            if chosen then chosen[task.id] = pos end
            if gained ~= 0 then
                totalXp = totalXp + gained
                xp = xp + gained
                while xp >= (xpNeed[level] or 1e12) do
                    xp = xp - xpNeed[level]
                    level = level + 1
                    if trace then trace[#trace + 1] = {e = "level", t = t, level = level} end
                end
            end
            if limit ~= nil and t > limit then
                result = {t + 1e6, level, totalXp, grind}
                break
            end
        end
    end
    self:_tick()
    local state
    if wantState then
        local nodes, open = {}, {}
        for k, f in ipairs(self.flights) do
            if floor(mask / self.pow2[k]) % 2 == 1 then nodes[f.node] = true end
        end
        for q in pairs(accepted) do
            if not done[q] then open[q] = true end
        end
        local openCount = 0
        for _ in pairs(open) do openCount = openCount + 1 end
        local rest = {}
        for k, v in pairs(remaining) do rest[k] = v end
        state = {pos = pos, x = self.sx[pos], y = self.sy[pos], level = level, xp = xp, accepted = open,
            remaining = rest, nodes = nodes, bind = bind > 0 and self.inns[bind].npc or nil,
            hearthIn = max(0.0, hsReady - t), open = openCount, done = done, secs = t, totalXp = totalXp,
            shares = {travel = tTravel, onsite = tOnsite, talk = tTalk, grind = grind, other = tOther}}
    end
    if result then return result[1], result[2], result[3], result[4], state end
    return t, level + xp / (xpNeed[level] or 1e12), totalXp, grind, state
end

-- Seconds of killing at the character's level to get from (level, xp) to the fractional level `target` (0 when already
-- there: no credit for going beyond).
function Planner:GrindToLevel(level, xp, target)
    local whole = floor(target)
    local secs = 0.0
    if level < whole then
        secs = self:GrindSecs(level, xp, whole)
        level, xp = whole, 0.0
    end
    if level == whole then
        local need = (target - whole) * (self.xpNeed[whole] or 1e12) - xp
        if need > 0 then
            secs = secs + need / (mobXp(level, level) / (fightSecs(level, level) + 8.0))
        end
    end
    return secs
end

-- Time to the level `target` (fractional): the simulation of the route plus the kills for levels from where it ends
-- up to the target. Going beyond the target gives nothing back. limit as in Simulate (the cost is at least the
-- simulation time, so a route that exceeds it is over the limit anyway).
function Planner:LevelCost(seq, target, limit)
    local t, lf = self:Simulate(seq, limit)
    if limit ~= nil and t > limit then return t end
    local level = floor(lf + 1e-9)
    local xp = max(0.0, (lf - level) * (self.xpNeed[level] or 1e12))
    return t + self:GrindToLevel(level, xp, target)
end

-- With a target level (SetTarget) Cost is the time to that level, without it the time to finish every task.
function Planner:SetTarget(level)
    self.targetLevel = level
end

function Planner:Cost(seq, limit)
    if self.targetLevel then return self:LevelCost(seq, self.targetLevel, limit) end
    return (self:Simulate(seq, limit))
end

-- ------------------------------------------------------------------ construction
-- Quests in the order of the data (required level, level, id), prerequisites first.
function Planner:_order()
    local quests = {}
    for _, q in pairs(self.w.quests) do quests[#quests + 1] = q end
    table.sort(quests, function(a, b)
        if a.req ~= b.req then return a.req < b.req end
        if a.level ~= b.level then return a.level < b.level end
        return a.id < b.id
    end)
    local placed, out = {}, {}
    while #quests > 0 do
        local rest = {}
        for _, q in ipairs(quests) do
            local ok = true
            for _, t in ipairs(q.tasks) do
                for _, p in ipairs(t.preds) do
                    local pid = self.tasks[p].quest.id
                    if pid ~= q.id and not placed[pid] then ok = false end
                end
            end
            if ok then
                out[#out + 1] = q
                placed[q.id] = true
            else
                rest[#rest + 1] = q
            end
        end
        if #rest == #quests then                              -- cycle in the data: keep going anyway
            for _, q in ipairs(rest) do out[#out + 1] = q end
            break
        end
        quests = rest
    end
    return out
end

-- Range of insertion points (number of elements before the task) that keep the order rules.
function Planner:_window(seq, posmap, tid)
    local lo = 0
    for p in pairs(self.before[tid]) do
        local pp = posmap[p]
        if pp and pp > lo then lo = pp end
    end
    local hi = #seq
    for s in pairs(self.after[tid]) do
        local ps = posmap[s]
        if ps and ps - 1 < hi then hi = ps - 1 end
    end
    return lo, hi
end

local function positions(seq)
    local pm = {}
    for i, tid in ipairs(seq) do pm[tid] = i end
    return pm
end

function Planner:Valid(seq)
    local posmap = {}
    for i, tid in ipairs(seq) do
        if posmap[tid] then return false end
        posmap[tid] = i
    end
    for _, tid in ipairs(seq) do
        for _, p in ipairs(self.tasks[tid].preds) do
            if posmap[p] and posmap[p] >= posmap[tid] then return false end
        end
    end
    return true
end

-- Insert the tasks one after the other, each at the place the simulation likes best.
function Planner:_insertChain(seq, chain)
    for _, task in ipairs(chain) do
        local chosen = {}
        self:Simulate(seq, nil, nil, chosen)
        local posmap = positions(seq)
        local lo, hi = self:_window(seq, posmap, task.id)
        local cands = {}
        local startSite = self.startPos
        for g = lo, hi do
            if #task.sites == 0 then
                cands[#cands + 1] = {0.0, g}
            else
                local a = startSite
                if g > 0 then a = chosen[seq[g]] or startSite end
                local b = nil
                if g < #seq then b = chosen[seq[g + 1]] end
                local best = nil
                for _, s in ipairs(task.sites) do
                    local d = self:_run(a, s)
                    if b ~= nil then d = d + self:_run(s, b) - self:_run(a, b) end
                    if best == nil or d < best then best = d end
                end
                cands[#cands + 1] = {best, g}
            end
        end
        table.sort(cands, function(x, y)
            if x[1] ~= y[1] then return x[1] < y[1] end
            return x[2] < y[2]
        end)
        local gaps, seen = {}, {}
        for i = 1, min(6, #cands) do
            gaps[#gaps + 1] = cands[i][2]
            seen[cands[i][2]] = true
        end
        local span = hi - lo
        for k = 0, 8 do                                       -- and a few spread over the whole window
            local g = lo + floor(span * k / 8)
            if not seen[g] then
                gaps[#gaps + 1] = g
                seen[g] = true
            end
        end
        table.sort(gaps)
        local bestCost, bestG
        for _, g in ipairs(gaps) do
            local c = self:Cost(insertAt(seq, g, {task.id}), bestCost)
            if bestCost == nil or c < bestCost - 0.5 then bestCost, bestG = c, g end
        end
        seq = insertAt(seq, bestG, {task.id})
    end
    return seq
end

function Planner:Build(log)
    local seq = {}
    for _, q in ipairs(self:_order()) do
        local objs = {}
        for i, o in ipairs(q.objs) do objs[i] = o end
        -- objectives nearest first, starting from where the quest is accepted
        local chain, cur = {q.accept}, q.accept
        while #objs > 0 do
            local bi, bd
            for i, o in ipairs(objs) do
                local d = 0.0
                if #cur.sites > 0 and #o.sites > 0 then
                    d = nil
                    for _, a in ipairs(cur.sites) do
                        for _, b in ipairs(o.sites) do
                            local r = self:_run(a, b)
                            if d == nil or r < d then d = r end
                        end
                    end
                end
                if bd == nil or d < bd then bi, bd = i, d end
            end
            local nxt = table.remove(objs, bi)
            chain[#chain + 1] = nxt
            cur = nxt
        end
        chain[#chain + 1] = q.turnin
        seq = self:_insertChain(seq, chain)
        if log then log(string.format("  eingefügt: %s (%d Schritte)", q.name, #seq)) end
    end
    return seq
end

-- Take every quest out once and put it back where it fits best now.
function Planner:Reinsert(seq, best, better)
    local set = {}
    for _, tid in ipairs(seq) do set[self.tasks[tid].quest.id] = true end
    local quests = sortedKeys(set)
    shuffle(quests, self.nextInt)
    for _, qid in ipairs(quests) do
        local chain, rest = {}, {}
        for _, tid in ipairs(seq) do
            if self.tasks[tid].quest.id == qid then chain[#chain + 1] = self.tasks[tid] else rest[#rest + 1] = tid end
        end
        local trial = self:_insertChain(rest, chain)
        local c = self:Cost(trial)
        if c < best - 1.0 then
            best, seq = c, trial
            if better then better(seq) end
        end
    end
    return seq, best
end

-- ------------------------------------------------------------------ improvement
-- Insertion points next to the neighbours of the given tasks, ascending.
local function targetsFor(near, pm, tids)
    local set = {}
    for _, tid in ipairs(tids) do
        for _, nb in ipairs(near[tid]) do
            local p = pm[nb]
            if p then
                set[p - 1] = true
                set[p] = true
            end
        end
    end
    return sortedKeys(set)
end

-- better (optional): called with every order that beats the last one, so an interrupted run is not lost.
function Planner:Improve(seq, passes, log, better)
    passes = passes or 6
    local best = self:Cost(seq)
    for p = 1, passes do
        local start = best
        seq, best = self:Reinsert(seq, best, better)
        local order = copyRange(seq, 1, #seq)
        shuffle(order, self.nextInt)
        for _, tid in ipairs(order) do                         -- move one task
            local posmap = positions(seq)
            local i0 = posmap[tid] - 1
            local rest = copyRange(seq, 1, i0)
            copyRange(seq, i0 + 2, #seq, rest)
            local pm = positions(rest)
            local lo, hi = self:_window(rest, pm, tid)
            for _, g in ipairs(targetsFor(self.near, pm, {tid})) do
                if g >= lo and g <= hi and g ~= i0 then
                    local trial = insertAt(rest, g, {tid})
                    local c = self:Cost(trial, best)
                    if c < best - 1.0 then
                        best, seq = c, trial
                        if better then better(seq) end
                        break
                    end
                end
            end
        end
        for length = 2, 4 do                                   -- move a run of tasks
            local i0 = 0
            while i0 + length <= #seq do
                local seg = copyRange(seq, i0 + 1, i0 + length)
                local rest = copyRange(seq, 1, i0)
                copyRange(seq, i0 + length + 1, #seq, rest)
                local pm = positions(rest)
                local lo, hi = 0, #rest
                for _, tid in ipairs(seg) do
                    local a, b = self:_window(rest, pm, tid)
                    lo, hi = max(lo, a), min(hi, b)
                end
                for _, g in ipairs(targetsFor(self.near, pm, {seg[1], seg[#seg]})) do
                    if g >= lo and g <= hi and g ~= i0 then
                        local trial = insertAt(rest, g, seg)
                        local c = self:Cost(trial, best)
                        if c < best - 1.0 then
                            best, seq = c, trial
                            if better then better(seq) end
                            break
                        end
                    end
                end
                i0 = i0 + 1
            end
        end
        if log then log(string.format("  Durchgang %d: %s", p, fmtTime(best))) end
        if start - best < 5.0 then break end
    end
    return seq
end

-- ------------------------------------------------------------------ selection
-- Set of the quest and every quest of the plan that needs it.
function Planner:Dependents(qid)
    local out, stack = {[qid] = true}, {qid}
    while #stack > 0 do
        local cur = self.w.quests[table.remove(stack)]
        for _, list in ipairs({cur.turnin.succs, cur.accept.succs}) do
            for _, s in ipairs(list) do
                local other = self.tasks[s].quest.id
                if not out[other] then
                    out[other] = true
                    stack[#stack + 1] = other
                end
            end
        end
    end
    return out
end

-- Mode "schnell": drop quests (with everything that depends on them) that are slower than grinding.
-- Returns the route and a list of {quest id, ratio, seconds saved}.
function Planner:Prune(seq, factor, log)
    factor = factor or 1.0
    local dropped = {}
    while true do
        local t0, _, xp0 = self:Simulate(seq)
        local turnLevel = {}
        local trace = {}
        self:Simulate(seq, nil, trace)
        for _, ev in ipairs(trace) do
            if ev.e == "turnin" then turnLevel[ev.task.quest.id] = ev.level end
        end
        local set = {}
        for _, tid in ipairs(seq) do set[self.tasks[tid].quest.id] = true end
        local worst = nil
        for _, qid in ipairs(sortedKeys(set)) do
            local group = self:Dependents(qid)
            local trial = {}
            for _, tid in ipairs(seq) do
                if not group[self.tasks[tid].quest.id] then trial[#trial + 1] = tid end
            end
            local t1, _, xp1 = self:Simulate(trial)
            local dt, dxp = t0 - t1, xp0 - xp1
            if dt > 30.0 then
                local lvl = turnLevel[qid] or self.startLevel
                local rate = mobXp(lvl, lvl) / (fightSecs(lvl, lvl) + 8.0)
                local ratio = (dxp / dt) / rate
                if ratio < factor and (worst == nil or ratio < worst[1]) then
                    worst = {ratio, qid, group, dt}
                end
            end
        end
        if not worst then break end
        local kept = {}
        for _, tid in ipairs(seq) do
            if not worst[3][self.tasks[tid].quest.id] then kept[#kept + 1] = tid end
        end
        seq = kept
        local ids = sortedKeys(worst[3])
        for _, qid in ipairs(ids) do dropped[#dropped + 1] = {qid, worst[1], worst[4]} end
        if log then
            local names = {}
            for i, qid in ipairs(ids) do names[i] = self.w.quests[qid].name end
            log(string.format("  gestrichen: %s (%s, spart %s)", table.concat(names, ", "),
                worst[1] > 0 and string.format("%.0f %% der Grind-Rate", worst[1] * 100) or "bringt unterm Strich nichts",
                fmtTime(worst[4])))
        end
    end
    return seq, dropped
end

-- ------------------------------------------------------------------ optional quests
-- Groups of quests that lie close together: the quests of one quest giver and the quests whose first site is within
-- `radius` of the first site of a quest. Each group is closed over Dependents. Returns a list of quest id sets.
function Planner:_groups(qids, radii)
    local anchor, giver = {}, {}
    for _, qid in ipairs(qids) do
        local q = self.w.quests[qid]
        for _, task in ipairs({q.accept, q.turnin}) do
            if not anchor[qid] and #task.sites > 0 then anchor[qid] = task.sites[1] end
        end
        if #q.accept.sites > 0 then
            local k = q.accept.sites[1]
            giver[k] = giver[k] or {}
            giver[k][#giver[k] + 1] = qid
        end
    end
    local out, seen = {}, {}
    local function add(list)
        local set = {}
        for _, qid in ipairs(list) do
            for d in pairs(self:Dependents(qid)) do set[d] = true end
        end
        local key = table.concat(sortedKeys(set), ",")
        if not seen[key] then
            seen[key] = true
            out[#out + 1] = set
        end
    end
    for _, qid in ipairs(qids) do add({qid}) end
    for _, k in ipairs(sortedKeys(giver)) do
        if #giver[k] > 1 then add(giver[k]) end
    end
    for _, radius in ipairs(radii) do
        for _, qid in ipairs(qids) do
            local a = anchor[qid]
            if a then
                local list = {}
                for _, other in ipairs(qids) do
                    local b = anchor[other]
                    if b and hypot(self.sx[a] - self.sx[b], self.sy[a] - self.sy[b]) <= radius then
                        list[#list + 1] = other
                    end
                end
                if #list > 1 then add(list) end
            end
        end
    end
    return out
end

-- Mode "schnell": quests are optional. Searches the set of quests that reaches the level `target` (fractional)
-- fastest, the cost being LevelCost (kills for levels at the end included). Moves: drop one quest or a group of
-- quests that lie close together (each with everything that depends on it), put dropped quests back where they fit
-- best, and Improve of the new route; a move counts only when the cost gets lower. While it runs Cost is the time
-- to the target. opts: rounds (default 3), passes (Improve passes per round, default 2), radii (yards, default
-- {150, 400}), log. Returns the route, its cost and the list of dropped quest ids.
function Planner:Select(seq, target, opts)
    opts = opts or {}
    local rounds, passes, radii, log = opts.rounds or 3, opts.passes or 2, opts.radii or {150.0, 400.0}, opts.log
    local old = self.targetLevel
    self.targetLevel = target
    local best = self:LevelCost(seq, target)
    local units = {}                                         -- dropped: list of {quests = set, tasks = {task ids}}
    local function present(route)
        local set = {}
        for _, tid in ipairs(route) do set[self.tasks[tid].quest.id] = true end
        return set
    end
    for round = 1, rounds do
        local start = best
        local groups = self:_groups(sortedKeys(present(seq)), radii)
        while true do                                        -- drop: the best move first, until none gains
            local inSeq = present(seq)
            local bestTrial, bestCost, bestSet
            for _, set in ipairs(groups) do
                local hit = false
                for qid in pairs(set) do
                    if inSeq[qid] then hit = true break end
                end
                if hit then
                    local trial = {}
                    for _, tid in ipairs(seq) do
                        if not set[self.tasks[tid].quest.id] then trial[#trial + 1] = tid end
                    end
                    local c = self:LevelCost(trial, target, bestCost or best)
                    if c < (bestCost or best) - 1.0 then bestTrial, bestCost, bestSet = trial, c, set end
                end
            end
            if not bestTrial then break end
            local unit = {quests = {}, tasks = {}}
            for _, tid in ipairs(seq) do
                local qid = self.tasks[tid].quest.id
                if bestSet[qid] then
                    unit.tasks[#unit.tasks + 1] = tid
                    unit.quests[qid] = true
                end
            end
            units[#units + 1] = unit
            if log then
                log(string.format("  gestrichen: %d Quests, %s -> %s", #sortedKeys(unit.quests), fmtTime(best), fmtTime(bestCost)))
            end
            seq, best = bestTrial, bestCost
            groups = self:_groups(sortedKeys(present(seq)), radii)
        end
        local k = #units                                     -- put back: newest first
        while k >= 1 do
            local unit = units[k]
            local inSeq = present(seq)
            local ok = true
            for _, tid in ipairs(unit.tasks) do
                for _, p in ipairs(self.tasks[tid].preds) do
                    local pq = self.tasks[p].quest.id
                    if not inSeq[pq] and not unit.quests[pq] then ok = false end
                end
            end
            if ok then
                local chain = {}
                for i, tid in ipairs(unit.tasks) do chain[i] = self.tasks[tid] end
                local trial = self:_insertChain(seq, chain)
                local c = self:LevelCost(trial, target)
                if c < best - 1.0 then
                    seq, best = trial, c
                    table.remove(units, k)
                    if log then log(string.format("  zurück: %d Quests, %s", #sortedKeys(unit.quests), fmtTime(best))) end
                end
            end
            k = k - 1
        end
        seq = self:Improve(seq, passes)
        best = self:LevelCost(seq, target)
        if log then log(string.format("  Runde %d: %s", round, fmtTime(best))) end
        if start - best < 5.0 then break end
    end
    self.targetLevel = old
    local dropped = {}
    for _, unit in ipairs(units) do
        for qid in pairs(unit.quests) do dropped[#dropped + 1] = qid end
    end
    table.sort(dropped)
    return seq, best, dropped
end

-- ------------------------------------------------------------------ continent change (offline tools)
-- Cost of changing the continent between two sections (used by _dev/tools/zenialquest_blocks.py and _eval.py, which must
-- compute the same): the way from the character to the departure of a ship or zeppelin (on foot, by the known flight
-- points or by a ready hearthstone, whatever is fastest) + the wait for the boat + the ride (seconds of
-- data.travel.transports). The way from the arrival to the first place is NOT part of it: the next section starts at
-- the arrival and its simulation walks it.
P.TRANSPORT_WAIT = 150.0     -- assumed mean wait for a ship or zeppelin (the data holds only the ride; cycles of 3 to 6 minutes)
P.CROSSING_FALLBACK = 1800.0 -- without any transport between the two continents in the data set

local netCache = setmetatable({}, {__mode = "k"})

-- Flight points of the continent the character knows: list of {node, x, y} and the shortest flight times between them.
local function flightNet(data, known, cont)
    local direct = netCache[data]
    if not direct then
        direct = {}
        for _, path in ipairs(data.travel.paths) do
            direct[path[1]] = direct[path[1]] or {}
            direct[path[1]][path[2]] = path[3]
        end
        netCache[data] = direct
    end
    local list = {}
    for _, f in ipairs(data.travel.flight) do
        local pl = data.places[f[3]]
        local zone = pl and data.zones[pl[1]]
        if known and known[f[1]] and zone and zone.c == cont then list[#list + 1] = {node = f[1], x = pl[4], y = pl[5]} end
    end
    local m = {}
    for i, a in ipairs(list) do
        m[i] = {}
        for j, b in ipairs(list) do
            m[i][j] = (i == j) and 0.0 or (direct[a.node] and direct[a.node][b.node]) or nil
        end
    end
    for k = 1, #list do
        for i = 1, #list do
            local mik = m[i][k]
            if mik then
                for j = 1, #list do
                    local mkj = m[k][j]
                    if mkj and (m[i][j] == nil or mik + mkj < m[i][j]) then m[i][j] = mik + mkj end
                end
            end
        end
    end
    return {list = list, m = m}
end

-- Seconds from (ax, ay) to (bx, by) on one continent: on foot or by the known flight points (rules of Planner:Travel).
-- Also returns the two flight points (entries of net.list), nil on foot.
local function travelSecs(net, ax, ay, bx, by)
    local run = hypot(ax - bx, ay - by) * DETOUR / RUN_SPEED
    if run < 150.0 or #net.list < 2 then return run end
    local best, from, to = run, nil, nil
    for i, a in ipairs(net.list) do
        local sai = hypot(ax - a.x, ay - a.y) * DETOUR / RUN_SPEED
        if sai < best then
            for j, b in ipairs(net.list) do
                local mij = net.m[i][j]
                if i ~= j and mij then
                    local c = sai + mij + hypot(b.x - bx, b.y - by) * DETOUR / RUN_SPEED + FLIGHT_OVERHEAD
                    if c < best then best, from, to = c, a, b end
                end
            end
        end
    end
    return best, from, to
end
P.TravelSecs = travelSecs

-- The net of a continent, kept in `cache` ({[continent] = net}, optional) as long as the known points stay the same.
local function netOf(data, known, cont, cache)
    if not cache or cont == nil then return flightNet(data, known, cont) end
    if not cache[cont] then cache[cont] = flightNet(data, known, cont) end
    return cache[cont]
end
P.FlightNet = netOf

-- Flight master and innkeeper of the data set as the interface needs them: {kind, node, npc, name, zone, zx, zy, x, y}.
local function service(data, kind, npc, pidx, name, node)
    local pl = data.places[pidx]
    if not pl then return nil end
    return {kind = kind, npc = npc, node = node, name = name, zone = pl[1], zx = pl[2], zy = pl[3], x = pl[4], y = pl[5],
        continent = data.zones[pl[1]] and data.zones[pl[1]].c, who = {"n", npc}}
end
local function nameOf(rec, fallback)
    if not rec then return fallback end
    return rec.de and rec.de ~= "" and rec.de or rec.n
end
function P.FlightRecord(data, node)
    for _, f in ipairs(data.travel.flight) do
        if f[1] == node then
            return service(data, "flight", f[2], f[3], string.match(nameOf(data.travel.nodes[node], "?"), "^[^,]*"), node)
        end
    end
end
function P.InnRecord(data, npc)
    for _, i in ipairs(data.travel.inns) do
        if i[1] == npc then return service(data, "inn", npc, i[2], nameOf(data.npcs[npc], "NPC " .. npc)) end
    end
end

-- The best ship or zeppelin from continent `from` to `to` for a character in `state` ({x, y, nodes, bind, hearthIn}, as
-- Planner:Simulate returns it), who wants to get to the world position (tx, ty) on the other continent. The best one
-- minimises leg + wait + ride + the way from its arrival to (tx, ty). Returns {secs = leg + wait + ride, leg, ride, x, y
-- (the arrival), hearth (true when the hearthstone is used for the leg), hearthIn (cooldown left on arrival), transport
-- (index in data.travel.transports), onward = seconds from the arrival to (tx, ty), depart, arrive = place indexes,
-- flight, onwardFlight = {from, to} flight masters of the two ways or nil}. state.nets: cache for the flight nets.
-- Without a connection in the data: the fallback seconds, standing at (tx, ty).
function P.Crossing(data, state, from, to, tx, ty)
    local netFrom, netTo = netOf(data, state.nodes, from, state.nets), netOf(data, state.nodes, to, state.nets)
    local inn
    if state.bind and (state.hearthIn or 0) <= 0 then
        for _, i in ipairs(data.travel.inns) do
            local pl = data.places[i[2]]
            local zone = pl and data.zones[pl[1]]
            if i[1] == state.bind and zone and zone.c == from then inn = pl end
        end
    end
    local best
    for index, t in ipairs(data.travel.transports or {}) do
        for _, pair in ipairs({{t[4], t[5]}, {t[5], t[4]}}) do
            local a, b = data.places[pair[1]], data.places[pair[2]]
            local za, zb = a and data.zones[a[1]], b and data.zones[b[1]]
            if za and zb and za.c == from and zb.c == to then
                local leg, hearth, f1, f2 = 0.0, false, nil, nil
                if state.x and state.y then leg, f1, f2 = travelSecs(netFrom, state.x, state.y, a[4], a[5]) end
                if inn then
                    local alt, g1, g2 = travelSecs(netFrom, inn[4], inn[5], a[4], a[5])
                    alt = HEARTH_CAST + alt
                    if alt < leg - HEARTH_MIN_SAVING then leg, hearth, f1, f2 = alt, true, g1, g2 end
                end
                local secs = leg + P.TRANSPORT_WAIT + t[3]
                local onward, o1, o2 = travelSecs(netTo, b[4], b[5], tx, ty)
                local total = secs + onward
                if not best or total < best.total then
                    best = {total = total, secs = secs, leg = leg, ride = t[3], x = b[4], y = b[5], hearth = hearth,
                        transport = index, onward = onward, depart = pair[1], arrive = pair[2],
                        points = {f1, f2}, onwardPoints = {o1, o2}}
                end
            end
        end
    end
    if not best then
        return {secs = P.CROSSING_FALLBACK, leg = 0.0, ride = P.CROSSING_FALLBACK, x = tx, y = ty, hearth = false,
            hearthIn = max(0.0, (state.hearthIn or 0.0) - P.CROSSING_FALLBACK)}
    end
    best.hearthIn = best.hearth and max(0.0, HEARTH_COOLDOWN - (best.secs - HEARTH_CAST))
        or max(0.0, (state.hearthIn or 0.0) - best.secs)
    best.total = nil
    local function flight(points)
        return points[1] and {P.FlightRecord(data, points[1].node), P.FlightRecord(data, points[2].node)} or nil
    end
    best.flight, best.onwardFlight = flight(best.points), flight(best.onwardPoints)
    best.points, best.onwardPoints = nil, nil
    return best
end
