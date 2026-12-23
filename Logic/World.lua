local _, NS = ...
-- ZENIAL Quest: builds the world (quests, tasks, sites, order rules, services) from the data set. Pure logic, no client calls.
-- Port of prototype/zq_dataset.py (DatasetWorld); field names follow the Python objects Site, Task and Quest.
--
-- Numbering differs from the prototype in one way: Lua counts from 1. Task ids, site ids (task.sites, preds, succs,
-- world.startSite), the objective index task.obj and place indexes (site.ref = {"p", place}) are the Python numbers + 1.
-- The order is the same as in the prototype, so task id N is Python task N - 1. A stable key that does not depend on
-- the counting is (quest id, kind "A"/"O"/"T", objective index): see World:FindTask.
--
-- Use:  local world = NS.World.New(NS.Data.H, {race = "orc", class = "schamane", zones = {14, 1637, 17},
--           sortOnly = nil, maxQuestLevel = 20, dungeons = false, elite = false})
-- race and class are a name from W.RACES / W.CLASSES or the bit itself (up to 2^33, checked with arithmetic, the
-- client's bit library only has 32 bits).
-- In the game two more options carry the character's state (both sets of quest ids, both optional):
--   completed  quests the character has turned in: never part of the world, but they count as done prerequisites
--              (and strike the quests that exclude them);
--   active     quests in the log: the game has offered them, so prerequisite and exclusion checks never strike them.
-- entrance (optional, place indexes): a dungeon quest's objective without a place lies in the dungeon there.
-- only (optional, a set of quest ids): the world holds these quests and no others, wherever they lie (a dungeon route
-- passes the quests of the dungeon with their prerequisites and the zones of all their places).
-- also (optional, a set of quest ids): quests that belong to the world although they lie outside the zones, as far as they
-- are within reach (prerequisites of the start path for a character who left it, see Route.LeaveStart).
-- openContinent (optional, default off): a quest still has to START inside the zones, but its objectives and its turn-in
-- may lie in any other zone of the same continent (the capitals included); without it they strike the quest
-- ("outside"). The flight points and inns of the zones the quests touch join the services, so the planner can fly there.
-- Every struck quest has a reason: world.skipped[qid] is the German text of the prototype (reports, tests),
-- world.skipCode[qid] = {code, other quest id or level} for the interface: "level", "dungeon", "elite", "prereq",
-- "parent", "excl", "outside", "objective".
-- Yields are keyed by the source key of the data ("n123"); site.comp is an array of {key, kind, id, count}.
-- For the interface: task.target = {"n" | "o" | "i", id} (what an objective or an item start is about),
-- site.who = {"n" | "o", id} (the NPC or object of an accept or turn-in site) and, for objectives:
--   task.act      what the player does: "kill" | "collect" | "useitem" (task.useItem = item id) | "use" (object) | "talk" |
--                 "explore". From the data (W.Act), never from a text of the game.
--   task.chance   {[source key] = {value 0..1, "known" | "estimated"}} of a collect step or an item start. A source without
--                 an entry has no known chance; what the planner assumes for it is only in task.yields.
-- Values the data lacks are estimated and listed in world.assumptions (xp, count, yield, talk: {{quest id, text}}).
local W = {}
NS.World = W

W.RACES = {orc = 2, untot = 16, tauren = 32, troll = 128}
W.CLASSES = {krieger = 1, paladin = 2, jaeger = 4, schurke = 8, priester = 16, schamane = 64,
    magier = 128, hexer = 256, druide = 1024}

-- A place of the data set is an array (see the data file header and zenialquest_data.py).
local PL_Z, PL_X, PL_Y, PL_WX, PL_WY, PL_S, PL_N, PL_R, PL_LV, PL_EL, PL_D = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11

-- Objective without a count in the data set. Medians of the objectives WITH a count (both factions, 8 947 objectives;
-- measured with _dev/tools: single = one place with one spawn and at most one source):
--   single creature/object/item source:  1  (kill 87 % of 276, object 100 % of 114, item 93 % of 905 are exactly 1)
--   other items:                         4  (median of 2 522, mean 6.8; per spawn class 1 to 6)
--   other creatures, 2 to 5 spawns:      2  (median of 58)
--   other creatures (6+ spawns), objects: 8 (median of kills 8, 6+ spawns 8 to 10; objects: only 4 with a count, kept)
-- W.ASSUME_BY_SPAWNS = false gives the flat ASSUMED_COUNT for everything (the parity tests against the prototype).
W.ASSUMED_COUNT = 8
W.ASSUMED_COUNT_SINGLE = 1
W.ASSUMED_COUNT_ITEM = 4
W.ASSUMED_COUNT_FEW = 2
W.FEW_SPAWNS = 5
W.CREATURE_BAND = true        -- the level band of a world counts the creatures of a quest too (_creatureLevel)
W.BAND_TOP = 60
W.ASSUME_BY_SPAWNS = true
W.ASSUMED_YIELD_NPC = 0.35    -- drop chance of an item from a creature, when unknown
W.ASSUMED_YIELD_OBJECT = 1.0  -- items from an object, when unknown
W.DUNGEON_SOURCE_COUNT = 5    -- spawn weight per source at a dungeon site (the data set has 0 there)
W.SEASONAL_SORT = -22         -- quest sort "seasonal": never part of a path
W.MAX_CREATURE_LEVEL = 63     -- the data set holds 9999 for "??": above this a creature or place level is unknown
W.LEVEL_SPAN_MAX = 8          -- a creature level span wider than this is replaced by its lower level
W.LOG_LEVEL_ABOVE = 2         -- a quest in the log may lie this many levels above maxQuestLevel (higher ones come later)
W.LEAST_YIELD = 0.01          -- the planner never counts with less per kill: such a source is no plan, and a day of kills would
                              -- only spoil the levels of the steps after it (task.chance keeps the real value)
-- Kinds that never become part of a path.
W.IGNORED_KINDS = {pvp = true, raid = true, ["repeat"] = true, skill = true, rep = true, spell = true}

-- Experience to the next level, 1..60 (the data set has no such table; same values as the prototype).
W.XP_FOR_LEVEL = {
    [1] = 400, [2] = 900, [3] = 1400, [4] = 2100, [5] = 2800, [6] = 3600, [7] = 4500, [8] = 5400, [9] = 6500,
    [10] = 7600, [11] = 8800, [12] = 10100, [13] = 11400, [14] = 12900, [15] = 14400, [16] = 16000, [17] = 17700,
    [18] = 19400, [19] = 21300, [20] = 23200, [21] = 25200, [22] = 27300, [23] = 29400, [24] = 31700,
    [25] = 34000, [26] = 36400, [27] = 38900, [28] = 41400, [29] = 44300, [30] = 47400, [31] = 50800,
    [32] = 54500, [33] = 58600, [34] = 62800, [35] = 67100, [36] = 71600, [37] = 76100, [38] = 80800,
    [39] = 85700, [40] = 90700, [41] = 95800, [42] = 101000, [43] = 106300, [44] = 111800, [45] = 117500,
    [46] = 123200, [47] = 129100, [48] = 135100, [49] = 141200, [50] = 147500, [51] = 153900, [52] = 160400,
    [53] = 167100, [54] = 173900, [55] = 180800, [56] = 187900, [57] = 195000, [58] = 202300, [59] = 209800,
    [60] = 217400}

local floor = math.floor

-- Python truthiness: nil, false, 0, "" and empty tables are false.
local function truthy(value)
    if value == nil or value == false or value == 0 or value == "" then return false end
    if type(value) == "table" and next(value) == nil then return false end
    return true
end

-- Python `a or b`.
local function or2(a, b)
    if truthy(a) then return a end
    return b
end

local function setOf(list)
    local set = {}
    for _, value in ipairs(list or {}) do set[value] = true end
    return set
end

-- True when the two masks share a bit. Arithmetic instead of bit operations: the masks can exceed 32 bits.
local function sharesBit(mask, bits)
    for i = 0, 52 do
        local p = 2 ^ i
        if p > mask and p > bits then return false end
        if floor(mask / p) % 2 == 1 and floor(bits / p) % 2 == 1 then return true end
    end
    return false
end

local function keyParts(text)
    return string.sub(text, 1, 1), tonumber(string.sub(text, 2))
end

-- Intercept and slope of a least-squares line.
local function ols(xs, ys)
    local n = #xs
    local sx, sy = 0, 0
    for i = 1, n do sx = sx + xs[i]; sy = sy + ys[i] end
    local mx, my = sx / n, sy / n
    local den, num = 0, 0
    for i = 1, n do
        den = den + (xs[i] - mx) ^ 2
        num = num + (xs[i] - mx) * (ys[i] - my)
    end
    local b = den ~= 0 and num / den or 0
    return my - b * mx, b
end

-- What the player does for an objective of the data set, and the item to use for it. The pipeline decides (field `a`, `u`
-- = item; see ZenialQuestData/pipeline/quests.py _act); without the field the type says it. nil: reputation or a spell.
local ACT_OF_TYPE = {kill = "kill", use = "use", object = "use", item = "collect", explore = "explore", hint = "explore"}
function W.Act(o) return o.a or ACT_OF_TYPE[o.t], o.u end

-- Creature, object or item an objective is about: {"n" | "o" | "i", id}, or nil (a place, a hidden creature that only counts,
-- reputation, a spell).
local KIND_OF_TYPE = {kill = "n", use = "n", object = "o", item = "i"}
function W.Target(o)
    local kind = KIND_OF_TYPE[o.t]
    return kind and o.id and not o.m and o.a ~= "explore" and {kind, o.id} or nil
end

-- How many an objective asks for: the data, what a log of the account showed, 1 for a place or somebody to speak to; nil when
-- nobody knows it (the planner then assumes one, World:_assumedCount).
function W.Count(o, learned)
    if (o.c or 0) > 0 then return o.c end
    if type(learned) == "number" and learned > 0 then return learned end
    local act = W.Act(o)
    return (act == "talk" or act == "explore") and 1 or nil
end

local World = {}
World.__index = World
W.World = World

local function newTask(kind, quest)
    return {id = 0, kind = kind, quest = quest, sites = {}, obj = nil, need = 0, unit = "", yields = {},
        text = "", preds = {}, succs = {}, flag = ""}
end

local function newQuest(id)
    return {id = id, tasks = {}, objs = {}, notes = {}}
end

local function newSite(x, y, zone, zx, zy, label, kind, ref)
    return {idx = 0, x = x, y = y, zone = zone, zx = zx, zy = zy, label = label, kind = kind, ref = ref,
        dungeon = 0, comp = {}, n = 1, spread = 0, level = 0, elite = false}
end

function W.New(data, opts)
    assert(type(data) == "table" and data.quests, "World.New: data set missing")
    opts = opts or {}
    local self = setmetatable({}, World)
    local race, class = opts.race or "orc", opts.class or "schamane"
    self.raceBit = type(race) == "number" and race or W.RACES[race]
    self.classBit = type(class) == "number" and class or W.CLASSES[class]
    assert(self.raceBit and self.classBit, "World.New: unknown race or class")
    self.zones = setOf(opts.zones or {14, 1637, 17})
    self.open = opts.openContinent and true or false
    self.sortOnly = opts.sortOnly and setOf(opts.sortOnly) or nil
    self.only = opts.only
    self.also = opts.also or {}
    self.entrance = opts.entrance        -- places of the dungeon of a dungeon route: where its objectives without a place are
    self.maxQuestLevel = opts.maxQuestLevel or 20
    self.minQuestLevel = opts.minQuestLevel or 0      -- lower quests are left out silently, unless one is a prerequisite
    self.withDungeons, self.withElite = opts.dungeons and true or false, opts.elite and true or false
    self.completed = opts.completed or {}
    self.active = opts.active or {}
    self.counts = opts.counts or {}
    self.data = data
    self.build = tostring(data.game or "")
    self.revision = data.revision
    self.places, self.q, self.npcs, self.objects, self.items = data.places, data.quests, data.npcs, data.objects, data.items
    self.travel = data.travel
    self.sites, self.tasks, self.quests, self.questIds = {}, {}, {}, {}
    self.skipped, self.skipCode = {}, {}
    self.xpForLevel = {}
    for level, xp in pairs(W.XP_FOR_LEVEL) do self.xpForLevel[level] = xp end
    self.assumptions = {xp = {}, count = {}, yield = {}, talk = {}}
    self.levelFixes = {}
    self:_load()
    self:_build()
    return self
end

-- ------------------------------------------------------------------ loading
function World:_load()
    self.areaName = {}
    self.reachCache = {}
    self.touched = {}
    if self.open then
        self.continents = {}
        for z in pairs(self.zones) do
            local rec = self.data.zones[z]
            if rec and rec.c ~= nil then self.continents[rec.c] = true end
        end
    end
    for zid, z in pairs(self.data.zones) do
        self.areaName[zid] = or2(or2(z.de, z.n), tostring(zid))
    end
    self.allIds = {}
    for qid in pairs(self.q) do self.allIds[#self.allIds + 1] = qid end
    table.sort(self.allIds)
    self:_fitBounds()
    local byLevel = {}
    for _, rec in pairs(self.q) do
        if truthy(rec.xp) then
            local lvl = rec.l or 0
            byLevel[lvl] = byLevel[lvl] or {}
            table.insert(byLevel[lvl], rec.xp)
        end
    end
    self.xpMedian = {}
    for lvl, vals in pairs(byLevel) do
        table.sort(vals)
        local n = #vals
        local m = floor(n / 2)                 -- 0-based middle, as in the prototype
        if n % 2 == 1 then
            self.xpMedian[lvl] = vals[m + 1]
        else
            self.xpMedian[lvl] = (vals[m] + vals[m + 1]) / 2
        end
    end
end

-- World rectangle of every zone, fitted from its places (zone percent against yards).
function World:_fitBounds()
    self.bounds = {}
    for z in pairs(self.zones) do self:_fitZone(z) end
end

function World:_fitZone(z)
    local px, py, pwx, pwy = {}, {}, {}, {}
    for _, p in ipairs(self.places) do
        if p[PL_Z] == z and not truthy(p[PL_D]) then
            px[#px + 1], py[#py + 1], pwx[#pwx + 1], pwy[#pwy + 1] = p[PL_X], p[PL_Y], p[PL_WX], p[PL_WY]
        end
    end
    if #px >= 2 then
        local maxx, bx = ols(py, pwx)
        local maxy, by = ols(px, pwy)
        local zone = self.data.zones[z]
        self.bounds[z] = {maxx + 100 * bx, maxy + 100 * by, maxx, maxy, zone and zone.c}
    else
        self.bounds[z] = false
    end
end

-- World yards, continent and zone of a point on any map of the game (x, y 0..1), not only the zones of this world:
-- for arrow and distance when the character is outside the region. The fit of a new zone runs once (one pass over
-- the places). nil for maps without a zone of the data set (instances, the continent maps).
function World:PosOnMap(mapID, x, y)
    if not (mapID and x and y) then return nil end
    self._mapZone = self._mapZone or {}
    local z = self._mapZone[mapID]
    if z == nil then
        z = false
        for zid, rec in pairs(self.data.zones) do
            if rec.m == mapID then z = zid; break end
        end
        self._mapZone[mapID] = z
    end
    if not z then return nil end
    if self.bounds[z] == nil then self:_fitZone(z) end
    local wx, wy = self:WorldPos(z, x * 100, y * 100)
    if not wx then return nil end
    return wx, wy, self.data.zones[z].c, z
end

-- World yards and zone of a place of the data set (index into data.places).
function World:PlacePos(pidx)
    local p = self.places[pidx]
    if not p then return nil end
    return p[PL_WX], p[PL_WY], p[PL_Z]
end

-- Continent of a site (zone of the data set), nil when unknown.
function World:Continent(zone)
    local rec = self.data.zones[zone]
    return rec and rec.c
end

-- Zone of the data set (area id) for a map id of the game (C_Map), only zones of this world.
function World:MapZone(mapID)
    for z in pairs(self.zones) do
        local rec = self.data.zones[z]
        if rec and rec.m == mapID then return z end
    end
    if self.open then                                  -- another zone of the continent
        for zid, rec in pairs(self.data.zones) do
            if rec.m == mapID and self:_reaches(zid) then return zid end
        end
    end
    return nil
end

-- World yards of a point in percent (0..100) of a zone of this world, by the fit of _fitBounds; nil outside.
function World:WorldPos(zone, zx, zy)
    if self.bounds[zone] == nil then self:_fitZone(zone) end
    local b = self.bounds[zone]
    if not b then return nil end
    local wx = b[3] + (b[1] - b[3]) / 100 * zy
    local wy = b[4] + (b[2] - b[4]) / 100 * zx
    return wx, wy
end

function World:EstimateXp(level)
    if self.xpMedian[level] then return self.xpMedian[level] end
    local best, bestDist
    for l in pairs(self.xpMedian) do
        local dist = math.abs(l - level)
        if not best or dist < bestDist or (dist == bestDist and l < best) then best, bestDist = l, dist end
    end
    return best and self.xpMedian[best] or 0
end

-- ------------------------------------------------------------------ names
local function label(rec, fallback)
    if rec then return or2(rec.de, rec.n) end
    return fallback
end

function World:NpcName(id) return label(self.npcs[id], "NPC " .. id) end
function World:ObjectName(id) return label(self.objects[id], "Objekt " .. id) end
function World:ItemName(id) return label(self.items[id], "Gegenstand " .. id) end
function World:QuestName(id) return label(self.q[id], "Quest " .. id) end

-- ------------------------------------------------------------------ sites
function World:_addSite(site)
    local sites = self.sites
    sites[#sites + 1] = site
    site.idx = #sites
    return site.idx
end

function World:_inside(pidx)
    return self.zones[self.places[pidx][PL_Z]] == true
end

-- A zone is within reach: inside, or with openContinent on the continent of the zones.
function World:_reaches(zone)
    if self.zones[zone] then return true end
    if not self.open then return false end
    local r = self.reachCache[zone]
    if r == nil then
        local rec = self.data.zones[zone]
        r = rec ~= nil and rec.c ~= nil and self.continents[rec.c] == true
        self.reachCache[zone] = r
    end
    return r
end

-- Place for objectives and turn-ins: inside, or on the same continent with openContinent.
function World:_within(pidx)
    return self:_reaches(self.places[pidx][PL_Z])
end

function World:_levelRange(kind, id)
    if kind ~= "n" then return nil end
    local npc = self.npcs[id]
    local lv = npc and npc.lv
    if lv and #lv == 2 and lv[1] <= W.MAX_CREATURE_LEVEL and lv[2] <= W.MAX_CREATURE_LEVEL then return lv[1], lv[2] end
    return nil
end

-- Site of a starter or finisher (an NPC or object).
function World:_simpleSite(pidx, text, kind)
    local key = "single|" .. pidx .. "|" .. text
    if self._cache[key] then return self._cache[key] end
    local p = self.places[pidx]
    local s = newSite(p[PL_WX], p[PL_WY], p[PL_Z], p[PL_X], p[PL_Y], text, kind, {"p", pidx})
    s.dungeon = p[PL_D] or 0
    self._cache[key] = self:_addSite(s)
    return self._cache[key]
end

local function compLess(a, b)
    if a.kind ~= b.kind then return a.kind < b.kind end
    if a.id ~= b.id then return a.id < b.id end
    return (a.count or 0) < (b.count or 0)
end

-- Site of an objective: a cluster of spawn points.
-- `qlevel` (the quest's level) is the last resort for a place whose creature levels are all unknown.
function World:_areaSite(pidx, text, qlevel)
    local key = "area|" .. pidx .. "|" .. text .. "|" .. tostring(qlevel)
    if self._cache[key] then return self._cache[key] end
    local p = self.places[pidx]
    local dungeon = p[PL_D] or 0
    local s = newSite(p[PL_WX], p[PL_WY], p[PL_Z], p[PL_X], p[PL_Y], text, truthy(dungeon) and "dungeon" or "area", {"p", pidx})
    s.dungeon = dungeon
    local comp = {}
    local sources = p[PL_S] or {}                                     -- flat: key, count, key, count, ...
    for i = 1, #sources, 2 do
        local kind, id = keyParts(sources[i])
        local cnt = sources[i + 1]
        if truthy(dungeon) then cnt = or2(cnt, W.DUNGEON_SOURCE_COUNT) end
        comp[#comp + 1] = {key = sources[i], kind = kind, id = id, count = cnt}
    end
    table.sort(comp, compLess)
    s.comp = comp
    local n = p[PL_N]
    if not truthy(n) then
        if truthy(dungeon) then
            n = 0
            for _, c in ipairs(comp) do n = n + c.count end
        else
            n = 1
        end
        if not truthy(n) then n = 1 end
    end
    s.n = n
    s.spread = p[PL_R] or 0
    s.level = p[PL_LV] or 0
    if s.level > W.MAX_CREATURE_LEVEL then              -- averaged from unknown levels (9999): the known creatures, else the quest
        local tot, cnt = 0, 0
        for _, c in ipairs(comp) do
            local lo, hi = self:_levelRange(c.kind, c.id)
            if lo then
                local weight = math.max(1, c.count or 0)
                tot, cnt = tot + (lo + hi) / 2 * weight, cnt + weight
            end
        end
        s.level = cnt > 0 and tot / cnt or math.min(qlevel or 0, W.MAX_CREATURE_LEVEL)
    end
    -- a creature with an implausible level span (Echeyakee 16-60): use its lower level
    local wide = false
    local spans = {}
    for i, c in ipairs(comp) do
        local lo, hi = self:_levelRange(c.kind, c.id)
        spans[i] = lo and {lo, hi} or false
        if lo and hi - lo > W.LEVEL_SPAN_MAX then wide = true end
    end
    if wide then
        local tot, cnt = 0, 0
        for i, c in ipairs(comp) do
            local r = spans[i]
            if r then
                local lvl = (r[2] - r[1] > W.LEVEL_SPAN_MAX) and r[1] or (r[1] + r[2]) / 2
                local weight = math.max(1, c.count or 0)
                tot = tot + lvl * weight
                cnt = cnt + weight
            end
        end
        if cnt > 0 then
            s.level = tot / cnt
            self.levelFixes[comp[1].key] = true
        end
    end
    s.elite = truthy(p[PL_EL]) or truthy(dungeon)
    self._cache[key] = self:_addSite(s)
    return self._cache[key]
end

-- Sites of starters/finishers {{"n", id, {places}}, ...}. Returns the site ids and true if an entry exists.
function World:_singleSites(entries, wide)
    local ids, found = {}, false
    local fits = wide and self._within or self._inside
    for _, ent in ipairs(entries or {}) do
        if ent[1] == "n" or ent[1] == "o" then
            found = true
            local text = ent[1] == "n" and self:NpcName(ent[2]) or self:ObjectName(ent[2])
            for _, pidx in ipairs(ent[3]) do
                if fits(self, pidx) then
                    local sid = self:_simpleSite(pidx, text, ent[1] == "n" and "npc" or "obj")
                    self.sites[sid].who = self.sites[sid].who or {ent[1], ent[2]}   -- for the interface
                    local present = false
                    for _, have in ipairs(ids) do
                        if have == sid then present = true; break end
                    end
                    if not present then ids[#ids + 1] = sid end
                end
            end
        end
    end
    return ids, found
end

-- ------------------------------------------------------------------ quests
-- Whether the character may take the quest at all: race, class and kind (no raid, PvP, repeatable, seasonal ones).
function W.Takes(rec, raceBit, classBit)
    local r, cl = rec.r or 0, rec.cl or 0
    if truthy(r) and not sharesBit(r, raceBit) then return false end
    if truthy(cl) and not sharesBit(cl, classBit) then return false end
    for _, kind in ipairs(rec.k or {}) do
        if W.IGNORED_KINDS[kind] then return false end
    end
    local z = rec.z
    if z == W.SEASONAL_SORT or (setOf(rec.k).event and (z or 0) < 0) then return false end
    return true
end

-- true = candidate, false = silently ignored.
function World:_candidate(rec, qid)
    if qid and self.completed[qid] then return false end
    local r, cl = rec.r or 0, rec.cl or 0
    if truthy(r) and not sharesBit(r, self.raceBit) then return false end
    if truthy(cl) and not sharesBit(cl, self.classBit) then return false end
    local kinds = setOf(rec.k)
    for ignored in pairs(W.IGNORED_KINDS) do
        if kinds[ignored] then return false end
    end
    local z = rec.z
    if z == W.SEASONAL_SORT or (kinds.event and (z or 0) < 0) then return false end
    if self.sortOnly ~= nil and not self.sortOnly[z or false] then return false end
    if self.only then return qid ~= nil and self.only[qid] == true end
    if qid and self.also[qid] then return true end
    if z and self.zones[z] then return true end
    -- a quest in the log may lie anywhere within reach (openContinent: the continent), the others must touch the zones
    local fits = qid and self.active[qid] and self._within or self._inside
    for _, group in ipairs({rec.s or {}, rec.e or {}}) do
        for _, ent in ipairs(group) do
            for _, p in ipairs(ent[3]) do
                if fits(self, p) then return true end
            end
        end
    end
    for _, o in ipairs(rec.o or {}) do
        for _, p in ipairs(o.p or {}) do
            if fits(self, p) then return true end
        end
    end
    return false
end

local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

function World:_build()
    self._cache = {}
    local wanted = {}
    for _, qid in ipairs(self.allIds) do
        if self:_candidate(self.q[qid], qid) then wanted[#wanted + 1] = qid end
    end
    local children = {}
    for _, qid in ipairs(self.allIds) do
        for _, c in ipairs(self.q[qid].ch or {}) do children[c] = qid end
    end
    -- quests below minQuestLevel that a quest of the level range needs first (prerequisites, main quests)
    local needed = {}
    if self.minQuestLevel > 0 then
        local function mark(qid)
            if needed[qid] then return end
            needed[qid] = true
            local rec = self.q[qid]
            if not rec then return end
            for _, p in ipairs(rec.pg or {}) do mark(p) end
            for _, p in ipairs(rec.ps or {}) do mark(p) end
            local parent = or2(rec.pa, children[qid])
            if parent then mark(parent) end
        end
        for _, qid in ipairs(wanted) do
            local rec = self.q[qid]
            if (rec.l or 1) >= self.minQuestLevel then
                for _, p in ipairs(rec.pg or {}) do mark(p) end
                for _, p in ipairs(rec.ps or {}) do mark(p) end
                local parent = or2(rec.pa, children[qid])
                if parent then mark(parent) end
            end
        end
    end
    self.neededLow = needed
    local built = {}
    local completed = self.completed
    for _, qid in ipairs(wanted) do
        local quest, reason, code, arg = self:_makeQuest(qid, self.q[qid], children)
        if quest then
            built[qid] = quest
        elseif truthy(reason) then
            self.skipped[qid] = reason
            self.skipCode[qid] = {code, arg}
        end
    end
    -- A quest struck by `excl` can be a prerequisite or main quest of another one: check again until nothing changes.
    repeat
        local changed = true
        while changed do
            changed = false
            for _, qid in ipairs(wanted) do
                local quest = built[qid]
                if quest and not self.active[qid] then
                    local bad, code
                    if truthy(quest.pre_group) and (function()
                        for _, p in ipairs(quest.pre_group) do
                            if not built[p] and not completed[p] then return true end
                        end
                        return false
                    end)() then
                        bad, code = "Vorquest fehlt im Plan", "prereq"
                    elseif truthy(quest.pre_single) and (function()
                        for _, p in ipairs(quest.pre_single) do
                            if built[p] or completed[p] then return false end
                        end
                        return true
                    end)() then
                        bad, code = "Vorquest fehlt im Plan", "prereq"
                    elseif truthy(quest.parent) and not built[quest.parent] and not self.active[quest.parent] then
                        bad, code = "Hauptquest fehlt im Plan", "parent"
                    end
                    if bad then
                        local first
                        if truthy(quest.pre_group) then first = quest.pre_group[1]
                        elseif truthy(quest.pre_single) then first = quest.pre_single[1]
                        else first = quest.parent end
                        local why = self.skipped[first]
                        self.skipped[qid] = bad .. (why and (" (" .. why .. ")") or "")
                        self.skipCode[qid] = {code, first}
                        built[qid] = nil
                        changed = true
                    end
                end
            end
        end
        local struck = false
        for _, qid in ipairs(wanted) do
            local quest = built[qid]
            if quest then
                for _, other in ipairs(quest.excl or {}) do
                    -- the character took the other one: turned in, or in the log (whatever the ids are)
                    if (completed[other] or self.active[other]) and not self.active[qid] then
                        self.skipped[qid] = "schließt sich mit " .. other .. " aus"
                        self.skipCode[qid] = {"excl", other}
                        built[qid] = nil
                        struck = true
                        break
                    end
                    if built[other] and other > qid and not self.active[other] then
                        self.skipped[other] = "schließt sich mit " .. qid .. " aus"
                        self.skipCode[other] = {"excl", qid}
                        built[other] = nil
                        struck = true
                    end
                end
            end
        end
    until not struck
    self.quests = built
    for _, qid in ipairs(wanted) do
        local quest = built[qid]
        if quest then
            self.questIds[#self.questIds + 1] = qid
            local single, satisfied = {}, false
            for _, p in ipairs(quest.pre_single or {}) do
                if completed[p] then satisfied = true end                 -- one of them is enough
                if built[p] then single[#single + 1] = p end
            end
            if satisfied then single = {} end
            quest.pre_single = single
            for _, t in ipairs(quest.tasks) do
                self.tasks[#self.tasks + 1] = t
                t.id = #self.tasks
            end
        end
    end
    if self.open then                                   -- zones with a site of the world: their services join
        for _, t in ipairs(self.tasks) do
            for _, sid in ipairs(t.sites) do self.touched[self.sites[sid].zone] = true end
        end
    end
    self:_link()
    local start = built[4641]
    self.startSite = (start and start.accept.sites[1]) or 1
    for _, qid in ipairs(self.questIds) do
        for _, note in ipairs(built[qid].notes) do
            local list = self.assumptions[note[1]]
            list[#list + 1] = {qid, note[2]}
        end
    end
end

-- Returns the quest, or nil and the reason ("" = silently ignored).
function World:_makeQuest(qid, rec, children)
    local quest = newQuest(qid)
    quest.name_en = rec.n or ""
    quest.name = self:QuestName(qid)
    quest.level, quest.req = rec.l or 1, rec.rl or 1
    local kinds = setOf(rec.k)
    quest.type = kinds.dungeon and 81 or (kinds.elite and 1 or 0)
    quest.pre_group, quest.pre_single = rec.pg, rec.ps
    quest.excl = rec.ex
    quest.parent = or2(rec.pa, children[qid])
    quest.zone = rec.z or 0
    quest.class_quest = truthy(rec.cl)

    -- accept
    local acc = newTask("A", quest)
    -- a quest in the log is accepted already: its quest giver may stand outside the zones (like a turn-in)
    acc.sites = self:_singleSites(rec.s, self.active[qid] or self.also[qid])
    if #acc.sites == 0 then
        for _, ent in ipairs(rec.s or {}) do
            if ent[1] == "i" then
                local ids = {}
                for _, p in ipairs(ent[3]) do
                    if self:_inside(p) then ids[#ids + 1] = self:_areaSite(p, self:ItemName(ent[2]), quest.level) end
                end
                if #ids > 0 then
                    acc.sites, acc.need, acc.unit = ids, 1.0, "item"
                    acc.target = {"i", ent[2]}
                    acc.text = "Gegenstand finden: " .. self:ItemName(ent[2])
                    acc.yields = self:_yields(ent[4] or {}, ids, nil)
                    acc.chance = self:_chances(ent[4], ent[5])
                    break
                end
            end
        end
    end
    if #acc.sites == 0 then return nil, "" end                       -- starts outside the region
    -- the band looks at the quest and at its creatures; a quest in the log is planned whatever its level
    local band = quest.level
    if not self.active[qid] and W.CREATURE_BAND then band = math.max(band, math.min(self:_creatureLevel(rec), W.BAND_TOP)) end
    if band < self.minQuestLevel and not self.neededLow[qid] and not self.active[qid] then return nil, "" end
    if band > self.maxQuestLevel + (self.active[qid] and W.LOG_LEVEL_ABOVE or 0) then
        return nil, string.format("später (Queststufe %d)", band), "level", band
    end
    if kinds.dungeon and not self.withDungeons then return nil, "Dungeonquest (Schalter aus)", "dungeon" end
    if kinds.elite and not self.withElite then return nil, "Gruppenquest (Schalter aus)", "elite" end
    quest.accept = acc

    -- XP
    if truthy(rec.xp) then
        quest.xp = rec.xp
    else
        quest.xp = self:EstimateXp(quest.level)
        quest.notes[#quest.notes + 1] = {"xp", string.format("Stufe %d: %d EP geschätzt", quest.level,
            floor(quest.xp + 0.5))}
    end

    -- objectives
    for _, o in ipairs(rec.o or {}) do
        local t, reason, code = self:_objective(quest, o)
        if reason then return nil, reason, code end
    end

    -- turn-in
    local fin = newTask("T", quest)
    local hasEnder
    fin.sites, hasEnder = self:_singleSites(rec.e, true)
    if hasEnder and #fin.sites == 0 then return nil, "führt aus dem Gebiet (Abgabe)", "outside" end
    quest.turnin = fin
    if not self.withDungeons then
        local dungeon = false
        for _, t in ipairs({acc, fin}) do
            for _, s in ipairs(t.sites) do
                if truthy(self.sites[s].dungeon) then dungeon = true end
            end
        end
        for _, t in ipairs(quest.objs) do
            for _, s in ipairs(t.sites) do
                if truthy(self.sites[s].dungeon) then dungeon = true end
            end
        end
        if dungeon then return nil, "Dungeonquest (Schalter aus)", "dungeon" end
    end
    quest.tasks = {acc}
    for _, t in ipairs(quest.objs) do quest.tasks[#quest.tasks + 1] = t end
    quest.tasks[#quest.tasks + 1] = fin
    return quest
end

-- Yield per source key. `given` is the data set's flat list {source, yield, source, yield, ...}. Missing ones are assumed.
-- Returns the yields and the number of assumed ones.
function World:_yields(given, siteIds, unit)
    local out = {}
    given = given or {}
    for i = 1, #given, 2 do
        local v = given[i + 1]
        if v ~= nil and v > 0 then out[given[i]] = math.max(v, W.LEAST_YIELD) end
    end
    local keys = {}
    for _, sid in ipairs(siteIds) do
        for _, c in ipairs(self.sites[sid].comp) do keys[c.key] = c.kind end
    end
    local missing = 0
    for key, kind in pairs(keys) do
        if out[key] == nil then
            if unit == "kill" or unit == "use" or unit == "object" then
                out[key] = 1.0
            else
                out[key] = kind == "o" and W.ASSUMED_YIELD_OBJECT or W.ASSUMED_YIELD_NPC
                missing = missing + 1
            end
        end
    end
    return out, missing
end

-- What the data says about the chance of each source ({source, yield, ...}; estimated: the yields are a guess; exact: the
-- same list with the chances that differ from the yield because several items come at once). A friendly NPC ("v...") hands
-- the item over: no chance.
function World:_chances(given, estimated, exact)
    local out = {}
    for i = 1, #(given or {}), 2 do
        local key, v = given[i], given[i + 1]
        if v > 0 and string.sub(key, 1, 1) ~= "v" then out[key] = {math.min(1, v), estimated and "estimated" or "known"} end
    end
    for i = 1, #(exact or {}), 2 do
        if out[exact[i]] then out[exact[i]][1] = exact[i + 1] end
    end
    return out
end

-- Count assumed for an objective whose count the data set lacks (see W.ASSUMED_COUNT). `places` are ALL places of the
-- objective (also those outside the zones): a single source with a single spawn means one creature, object or item.
function World:_assumedCount(unit, places)
    if not W.ASSUME_BY_SPAWNS then return W.ASSUMED_COUNT end
    local spawns, keys, nkeys = 0, {}, 0
    for _, p in ipairs(places) do
        local pl = self.places[p]
        spawns = spawns + (truthy(pl[PL_N]) and pl[PL_N] or 1)
        local src = pl[PL_S] or {}
        for i = 1, #src, 2 do
            if not keys[src[i]] then keys[src[i]] = true; nkeys = nkeys + 1 end
        end
    end
    if spawns == 1 and nkeys <= 1 then return W.ASSUMED_COUNT_SINGLE end
    if unit == "item" then return W.ASSUMED_COUNT_ITEM end
    if unit == "kill" and spawns <= W.FEW_SPAWNS then return W.ASSUMED_COUNT_FEW end
    return W.ASSUMED_COUNT
end

-- Level the character needs for the creatures of a quest (0 = none or unknown): of every objective its weakest place in
-- reach, of those the highest. A quest of level 48 with creatures of level 55 belongs in a later part of the path.
W.MOB_ABOVE = 2              -- as Planner MAX_MOB_ABOVE
function World:_creatureLevel(rec)
    local need = 0
    for _, o in ipairs(rec.o or {}) do
        local act = W.Act(o)
        if act == "kill" or act == "collect" then
            local weakest
            for _, pidx in ipairs(o.p or {}) do
                local p = self.places[pidx]
                local level = p[PL_LV] or 0
                if self:_within(pidx) and not truthy(p[PL_D]) then
                    if level <= 0 or level > W.MAX_CREATURE_LEVEL then weakest = 0; break end      -- no creature, or unknown
                    if weakest == nil or level < weakest then weakest = level end
                end
            end
            if weakest and weakest > 0 then need = math.max(need, math.ceil(weakest) - W.MOB_ABOVE) end
        end
    end
    return need
end

-- Adds the objective to the quest. Returns the task, or nil and a skip reason. task.unit is what the planner counts with:
-- "kill" (a fight each), "use" and "object" (a click each), "item" (by the yields), "explore".
function World:_objective(quest, o)
    local typ = o.t
    local ident = o.id                                               -- the id number (kind follows from the type)
    local act, useItem = W.Act(o)
    local unit, text
    if typ == "rep" then
        return nil, "Ziel braucht Ruf (nicht planbar)", "objective"
    elseif typ == "hint" or typ == "explore" then
        unit, text = "explore", or2(o.x, "Ort aufsuchen")
    elseif typ == "kill" or typ == "use" then
        unit, text = act == "kill" and "kill" or (act == "explore" and "explore" or "use"), self:NpcName(ident)
    elseif typ == "object" then
        unit, text = "object", self:ObjectName(ident)
    elseif typ == "item" then
        unit, text = "item", self:ItemName(ident)
    else
        return nil, string.format("Ziel ohne Fundort in den Daten (%s)", tostring(typ)), "objective"
    end
    local places = o.p or {}
    if #places == 0 and self.entrance and quest.type == 81 then places = self.entrance end   -- in the dungeon
    if #places == 0 then
        return nil, string.format("Ziel ohne Fundort in den Daten (%s)", tostring(text)), "objective"
    end
    local inside = {}
    for _, p in ipairs(places) do
        if self:_within(p) then inside[#inside + 1] = p end
    end
    if #inside == 0 then return nil, string.format("führt aus dem Gebiet (%s)", tostring(text)), "outside" end
    local t = newTask("O", quest)
    t.unit, t.text, t.act, t.useItem = unit, text, act, useItem
    t.target = W.Target(o)                                           -- what the interface names: creature, object, item
    if unit == "explore" then
        t.need = 1.0
        for i = 1, math.min(3, #inside) do t.sites[i] = self:_areaSite(inside[i], text, quest.level) end
        for _, sid in ipairs(t.sites) do                              -- a mark, not a group of creatures
            local s = self.sites[sid]
            s.comp, s.n, s.level = {}, 1, 0.0
        end
    else
        for i, p in ipairs(inside) do t.sites[i] = self:_areaSite(p, text, quest.level) end
        local missing
        t.yields, missing = self:_yields(o.y, t.sites, unit)
        if act == "collect" then t.chance = self:_chances(o.y, o.ye, o.ch) end
        local count = W.Count(o, self.counts[quest.id .. ":" .. (#quest.objs + 1)])      -- also what the log of the account showed
        if count then
            t.need = count
            if act == "talk" and not truthy(o.c) then
                quest.notes[#quest.notes + 1] = {"talk", text .. ": ohne Stückzahl, als Ansprechen (1×) gewertet"}
            end
        else
            t.need = self:_assumedCount(unit, places)
            quest.notes[#quest.notes + 1] = {"count", string.format("%s: Stückzahl %d angenommen", text, t.need)}
        end
        if missing > 0 then
            quest.notes[#quest.notes + 1] = {"yield", string.format("%s: Ausbeute bei %d Quellen angenommen", text, missing)}
        end
    end
    t.obj = #quest.objs + 1
    quest.objs[#quest.objs + 1] = t
    return t
end

-- Precedence between tasks: accept < objectives < turn-in, prerequisite turn-in < accept, breadcrumbs, chains.
function World:_link()
    local tasks = self.tasks
    local function edge(a, b)
        a.succs[#a.succs + 1] = b.id
        b.preds[#b.preds + 1] = a.id
    end
    local function reaches(a, b)
        local seen, stack = {}, {a.id}
        while #stack > 0 do
            local cur = table.remove(stack)
            if cur == b.id then return true end
            for _, n in ipairs(tasks[cur].succs) do
                if not seen[n] then
                    seen[n] = true
                    stack[#stack + 1] = n
                end
            end
        end
        return false
    end
    local quests = self.quests
    for _, qid in ipairs(self.questIds) do
        local quest = quests[qid]
        for _, o in ipairs(quest.objs) do
            edge(quest.accept, o)
            edge(o, quest.turnin)
        end
        edge(quest.accept, quest.turnin)
        -- a prerequisite or main quest that is done already or only in the log is not in the world: no edge
        for _, p in ipairs(quest.pre_group or {}) do
            if quests[p] then edge(quests[p].turnin, quest.accept) end
        end
        if truthy(quest.pre_single) then
            edge(quests[math.min(unpack(quest.pre_single))].turnin, quest.accept)
        end
        local parent = truthy(quest.parent) and quests[quest.parent]
        if parent then
            edge(parent.accept, quest.accept)
            edge(quest.turnin, parent.turnin)
        end
    end
    -- breadcrumbs (bc/br) and next-in-chain (nx): the earlier quest is turned in before the later one is accepted;
    -- an edge that would close a cycle is left out
    local soft = {}
    for _, qid in ipairs(self.questIds) do
        local rec = self.q[qid]
        for _, target in ipairs({rec.bc or false, rec.nx or false}) do      -- one quest each
            if truthy(target) then soft[#soft + 1] = {qid, target} end
        end
        for _, source in ipairs(rec.br or {}) do soft[#soft + 1] = {source, qid} end
    end
    local seen = {}
    for _, pair in ipairs(soft) do
        local a, b = pair[1], pair[2]
        local key = a .. ":" .. b
        if not seen[key] and a ~= b and quests[a] and quests[b] then
            seen[key] = true
            local ta, tb = quests[a].turnin, quests[b].accept
            if not contains(ta.succs, tb.id) and not reaches(tb, ta) then edge(ta, tb) end
        end
    end
end

-- "One of these quests" is linked to the first of them. When that one will not be done (avoid(qid) is true: left out by the
-- player, waiting), the quest comes after another one that will. Before a planner is built on the world.
function World:Relink(avoid)
    local tasks = self.tasks
    local function drop(list, value)
        for i = #list, 1, -1 do if list[i] == value then table.remove(list, i) end end
    end
    local function reaches(from, to)
        local seen, stack = {}, {from}
        while #stack > 0 do
            local cur = table.remove(stack)
            if cur == to then return true end
            for _, n in ipairs(tasks[cur].succs) do
                if not seen[n] then seen[n] = true; stack[#stack + 1] = n end
            end
        end
        return false
    end
    for _, qid in ipairs(self.questIds) do
        local quest = self.quests[qid]
        local list = quest.pre_single or {}
        if #list > 1 then
            local first = math.min(unpack(list))
            local best
            if avoid(first) then
                for _, p in ipairs(list) do
                    if not avoid(p) and (best == nil or p < best) then best = p end
                end
            end
            if best then
                local old, new, accept = self.quests[first].turnin, self.quests[best].turnin, quest.accept
                drop(old.succs, accept.id); drop(accept.preds, old.id)
                if not contains(new.succs, accept.id) and not reaches(accept.id, new.id) then
                    new.succs[#new.succs + 1] = accept.id
                    accept.preds[#accept.preds + 1] = new.id
                end
            end
        end
    end
end

-- Quests turned in since the world was built: "one of these quests" with one of them done asks for nothing any more, as in
-- a new world. avoid as for Relink. True when the links changed: a planner on the world then needs Planner:Relinked.
function World:Satisfy(completed, avoid)
    local changed = false
    for _, qid in ipairs(self.questIds) do
        local quest = self.quests[qid]
        local list = quest.pre_single or {}
        if #list > 1 then                                    -- with a single one the link goes with its turn-in
            for _, p in ipairs(list) do
                if completed[p] then quest.pre_single = {}; changed = true; break end
            end
        end
    end
    if not changed then return false end
    for _, task in ipairs(self.tasks) do task.preds, task.succs = {}, {} end
    self:_link()
    self:Relink(avoid)
    return true
end

-- The task of a quest by its stable key: kind "A" (accept), "T" (turn-in) or "O" with the objective index (1-based).
function World:FindTask(questId, kind, obj)
    local quest = self.quests[questId]
    if not quest then return nil end
    if kind == "A" then return quest.accept end
    if kind == "T" then return quest.turnin end
    return quest.objs[obj]
end

-- ------------------------------------------------------------------ travel helpers
-- A place whose services count: inside the zones, or in a zone with a site of the world (openContinent).
function World:_served(pidx)
    return self:_inside(pidx) or (self.open and self.touched[self.places[pidx][PL_Z]] == true)
end

-- Flight masters and inns of the region: {{kind, npc, name, site, node}}. Adds their sites to world.sites.
function World:Services()
    local out = {}
    for _, f in ipairs(self.travel.flight) do
        local node, npc, pidx = f[1], f[2], f[3]
        if self:_served(pidx) and not truthy(self.places[pidx][PL_D]) then
            local rec = self.travel.nodes[node] or {}
            local name = string.match(or2(or2(rec.de, rec.n), self:NpcName(npc)), "^[^,]*")
            local p = self.places[pidx]
            local s = newSite(p[PL_WX], p[PL_WY], p[PL_Z], p[PL_X], p[PL_Y], name, "flight", {"n", npc})
            out[#out + 1] = {kind = "flight", npc = npc, name = name, site = self:_addSite(s), node = node}
        end
    end
    for _, inn in ipairs(self.travel.inns) do
        local npc, pidx = inn[1], inn[2]
        if self:_served(pidx) and not truthy(self.places[pidx][PL_D]) then
            local p = self.places[pidx]
            local name = self:NpcName(npc)
            local s = newSite(p[PL_WX], p[PL_WY], p[PL_Z], p[PL_X], p[PL_Y], name, "inn", {"n", npc})
            out[#out + 1] = {kind = "inn", npc = npc, name = name, site = self:_addSite(s), node = 0}
        end
    end
    return out
end

-- Places with creatures to kill for experience: every area of the zones of this world, of the zones its quests touch and
-- of `here` (the zone the character stands in, optional), out of dungeons, without elite or friendly creatures. Adds the
-- sites the world does not have yet; returns the list of site ids. Before a planner is built on the world.
local placesOfZone = setmetatable({}, {__mode = "k"})        -- per data set: {[zone] = {place indexes with creatures}}
function World:GrindSites(here)
    local index = placesOfZone[self.data]
    if not index then
        index = {}
        for pidx, p in ipairs(self.places) do
            local level = p[PL_LV] or 0
            if level > 0 and level <= W.MAX_CREATURE_LEVEL and not truthy(p[PL_EL]) and not truthy(p[PL_D]) and p[PL_S] then
                index[p[PL_Z]] = index[p[PL_Z]] or {}
                table.insert(index[p[PL_Z]], pidx)
            end
        end
        placesOfZone[self.data] = index
    end
    local own = self.data.faction or "H"
    local function hostile(site)
        local any = false
        for _, c in ipairs(site.comp) do
            local npc = c.kind == "n" and self.npcs[c.id]
            if npc then
                if npc.f and string.find(npc.f, own, 1, true) then return false end
                any = true
            end
        end
        return any
    end
    local zones = {}
    for z in pairs(self.zones) do zones[z] = true end
    for z in pairs(self.touched) do zones[z] = true end
    if here then zones[here] = true end
    local have = {}
    for i, s in ipairs(self.sites) do
        if s.kind == "area" and s.ref then have[s.ref[2]] = i end
    end
    local list, order = {}, {}
    for z in pairs(zones) do order[#order + 1] = z end
    table.sort(order)
    for _, z in ipairs(order) do
        for _, pidx in ipairs(index[z] or {}) do
            local sid = have[pidx] or self:_areaSite(pidx, "", nil)
            local s = self.sites[sid]
            if s.level > 0 and not s.elite and s.dungeon == 0 and hostile(s) then list[#list + 1] = sid end
        end
    end
    return list
end

-- {[from node] = {[to node] = seconds}} for direct paths between the given nodes.
function World:FlightSeconds(nodes)
    local set = setOf(nodes)
    local out = {}
    for _, path in ipairs(self.travel.paths) do
        local a, b, sec = path[1], path[2], path[3]
        if set[a] and set[b] then
            out[a] = out[a] or {}
            out[a][b] = sec
        end
    end
    return out
end
