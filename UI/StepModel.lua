local _, NS = ...
-- What the step window shows, without any frame. Two parts:
--   M.Build()            reads the path (Q.Steps) and the game (log, bags) and returns the model:
--                        {now, items, goals, near, next}: the task of this moment, its use items, the other objectives of
--                        the same quest with the notes of the step, targets of other quests near by, the coming steps.
--   M.Layout(model, o)   places it for a width and a height by the numbers of one display (M.SPECS) and says what is
--                        shown and what is hidden: {height, cells, slots, hidden}. Every group that is cut ends with
--                        "+N more", the coming steps with the way to the whole path. Too low a window loses the coming steps first, then the near targets, then the other
--                        objectives; the card itself comes last.
-- The step window (UI/StepBar.lua) draws the cells, the target strip (UI/Targets.lua) lays its secure buttons over the
-- slots. In combat the slots stay where they were (o.fixed): the model of now is put into them, and a slot whose button
-- would do something else is marked (fits = false).
local Q, L, Tx, A, V = NS.Quest, NS.Labels, NS.Texts, NS.Adapter, NS.View
local M = {}
NS.StepModel = M

-- ------------------------------------------------------------------ measures: one table for the window and the strip
local G = {
    pad = 12,                       -- left and right margin
    top = 28, meta = 16, xp = 3,    -- head: the zone line, the level line, the experience line
    square = 40, squareY = 10, under = 8,       -- the square of the card, its place under the head, the air under it
    tightY = 6, tightUnder = 4,     -- the same two in the lowest window
    textX = 62, rowX = 38,          -- texts beside the square, texts of every row under it
    side = 64,                      -- the count at the right of the third line
    way = 80,                       -- arrow and distance at the right of the first line
    title = 18, third = 14,         -- a line of the title, the line under it (place or progress)
    bar = 8,                        -- the progress bar in the third line
    gap = 8, small = 3,             -- between two groups, between two kinds of rows
    line = 17, target = 24, item = 28, heading = 18, row = 24, tall = 36, zone = 20, foot = 24,
}
M.G = G

-- The three displays. goals, sources, near, next: rows shown at once (sources = creatures that drop one item).
M.SPECS = {
    compact = {compactHead = true, goals = 2, sources = 2, near = 3, next = 1, previewLine = true},
    standard = {goals = 5, sources = 3, near = 5, next = 3},
    detailed = {goals = 8, sources = 5, near = 6, next = 6, tall = true, nearOpen = true},
}
M.MORE_ROWS, M.MAX_ROWS = 10, 14    -- coming steps when opened with "more steps", with a height of the player's own
local NEAR_YARDS, FAR_YARDS = 250, 320      -- "near by": from here on a target belongs to the group, up to there it stays
local DIM_BELOW = 0.15              -- a creature that drops the item this rarely is shown dimmed

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e = pcall(fn, ...)
    if ok then return a, b, c, d, e end
    return nil
end

local function npcOf(target)
    if type(target) == "table" and target[1] == "n" and type(target[2]) == "number" then return target[2] end
end

-- ------------------------------------------------------------------ use items
-- Item functions: the client may only have them in C_Item (the old globals are gone there), older ones only globally.
local function itemSpell(id)
    return call(C_Item and C_Item.GetItemSpell, id) or call(GetItemSpell, id)
end
local function itemIcon(id)
    return call(GetItemIcon, id) or call(C_Item and C_Item.GetItemIconByID, id)
        or select(5, call(C_Item and C_Item.GetItemInfoInstant, id)) or select(5, call(GetItemInfoInstant, id))
end

-- The use item the quest log names for each quest in the log (the one Blizzard's tracker shows a button for):
-- {[quest id] = item id}. The log by index: no lookup function is needed.
local function logItems()
    local out, log = {}, C_QuestLog
    local shown = log and tonumber((call(log.GetNumQuestLogEntries))) or 0
    for index = 1, shown do
        local info = call(log.GetInfo, index)
        if type(info) == "table" and not info.isHeader and info.questID then
            local link = call(GetQuestLogSpecialItemInfo, index)
            out[info.questID] = type(link) == "string" and not A.Secret(link) and tonumber(link:match("item:(%d+)")) or nil
        end
    end
    return out
end

-- Item ids in the bags, each once; questOf[id] = the quest the game names for the item.
local function bagItems()
    local ids, has, questOf = {}, {}, {}
    local cont = C_Container
    local slotsOf = cont and cont.GetContainerNumSlots or GetContainerNumSlots
    local idOf = cont and cont.GetContainerItemID or GetContainerItemID
    for bag = 0, 4 do
        for slot = 1, call(slotsOf, bag) or 0 do
            local id = call(idOf, bag, slot)
            if id and not has[id] then
                has[id] = true; ids[#ids + 1] = id
                local info = call(cont and cont.GetContainerItemQuestInfo, bag, slot)
                if type(info) == "table" and info.isQuestItem == true then questOf[id] = tonumber(info.questID) end
            end
        end
    end
    return ids, has, questOf
end

-- Whether a quest of the data set belongs to the zone: its quest zone, or a place of one of its objectives.
local function inZone(data, qid, zone)
    local rec = data.quests and data.quests[qid]
    if type(rec) ~= "table" then return false end
    if rec.z == zone then return true end
    for _, o in ipairs(rec.o or {}) do
        for _, p in ipairs(o.p or {}) do
            local place = data.places and data.places[p]
            if place and place[1] == zone then return true end
        end
    end
    return false
end

-- Items to use, {id, icon, name, has, main, target}: first the one of the current task (main: named with its target, also
-- when it is not in the bags), then those of the coming steps, then those of log quests of the character's zone. No other
-- items of the bags.
local function collectItems(steps, now)
    local list, first = {}, steps[1]
    local fromLog = logItems()
    local ids, has, questOf = bagItems()
    local function add(id, fields)
        local item = fields or {}
        item.kind, item.id, item.icon, item.name, item.has = "item", id, itemIcon(id), Tx.ItemName(id), has[id] == true
        list[#list + 1] = item
        return item
    end
    local main
    if now.way then
        if now.lead.kind == "H" and A.HearthIn() then main = add(A.HEARTHSTONE, {main = true}); main.has = true end
    elseif now.type == "useitem" then
        local id = first.task.useItem or fromLog[first.quest]
        if id then main = add(id, {main = true, use = true, target = Tx.TargetName(first.task.target)}) end
    end
    for _, ev in ipairs(not main and first.before or {}) do        -- the path says "hearthstone" before the step
        if ev.e == "hearth" and #list == 0 and A.HearthIn() then add(A.HEARTHSTONE).has = true end
    end
    local wanted, targets = {}, {}
    for i, step in ipairs(steps) do
        if i > 15 then break end                                    -- the coming steps, not the whole path
        if step.quest and step.quest > 0 then wanted[step.quest] = true end
        local target = step.task and step.task.target
        if step.task and step.task.useItem then targets[step.task.useItem] = true end
        if type(target) == "table" and target[1] == "i" then targets[target[2]] = true end
    end
    local rank, ranked = {}, {}
    for qid, id in pairs(fromLog) do
        if qid == first.quest then rank[id] = 0 elseif wanted[qid] then rank[id] = math.min(rank[id] or 1, 1) end
    end
    local data = Q.Data()
    local mapID = data and A.Position()
    local zone = mapID and NS.Route and NS.Route.DataZone(data, mapID) or nil
    for _, id in ipairs(ids) do
        local quest = questOf[id]
        if quest and quest == first.quest then rank[id] = 0
        elseif not rank[id] and (targets[id] or (quest and wanted[quest])) then rank[id] = 1 end
    end
    for qid, id in pairs(fromLog) do
        if not rank[id] and zone and inZone(data, qid, zone) then rank[id] = 2 end
    end
    for _, id in ipairs(ids) do
        if rank[id] and id ~= A.HEARTHSTONE and not (main and main.id == id) and itemSpell(id) then ranked[#ranked + 1] = id end
    end
    table.sort(ranked, function(a, b)
        if rank[a] ~= rank[b] then return rank[a] < rank[b] end
        return a < b
    end)
    for _, id in ipairs(ranked) do
        local item = add(id)
        if #list == 1 and rank[id] == 0 then item.main = true end
    end
    return list
end

-- Icon of the use item of a step in a list, nil without one.
function M.ItemIcon(step)
    local id = step.task and step.task.useItem or (V.Type(step) == "use" and step.quest and logItems()[step.quest])
    return id and itemIcon(id) or nil
end

-- ------------------------------------------------------------------ targets
-- Creatures that drop the item of an objective: the shown chance first, those with an unknown one last: {{id, value, kind}}.
local function droppersOf(task)
    local out = {}
    for key, yield in pairs(type(task) == "table" and type(task.yields) == "table" and task.yields or {}) do
        local id = type(key) == "string" and tonumber(key:match("^n(%d+)$"))
        if id and yield > 0 then
            local value, kind = V.Chance(task, key)
            out[#out + 1] = {id = id, value = value, kind = kind}
        end
    end
    table.sort(out, function(a, b)
        if (a.value or -1) ~= (b.value or -1) then return (a.value or -1) > (b.value or -1) end
        return a.id < b.id
    end)
    return out
end

local function targetRow(npc, step, fields)
    local name = Tx.TargetName({"n", npc})
    if not name then return nil end
    local row = fields or {}
    row.kind, row.npc, row.name, row.step, row.creature = "target", npc, name, step, "n" .. npc
    return row
end

-- The rows of an objective's creatures: the creature itself, or those that drop the item. rank = how early
-- a row is shown when there is little room: the first source, open objectives, two more sources, what is done, the rest.
local function rowsOf(step, seen, out)
    local task = step.task
    local npc = npcOf(task and task.target)
    if npc then
        if seen[npc] then return end
        local kind = V.Type(step)
        local row = targetRow(npc, step, {key = step.key, type = kind, verb = V.ListVerb(kind), talk = kind == "talk" or nil,
            count = V.Count(step), rank = 3})
        if row then seen[npc] = row; out[#out + 1] = row end
        return
    end
    if type(task and task.target) ~= "table" or task.target[1] ~= "i" or V.Type(step) ~= "collect" then return end
    local n = 0
    for _, d in ipairs(droppersOf(task)) do
        local row = not seen[d.id] and targetRow(d.id, step, {source = true, type = "kill", value = d.value, chanceKind = d.kind,
            count = V.ChanceText(d.value, d.kind), dim = d.value ~= nil and d.value < DIM_BELOW})
        if row then
            n = n + 1
            row.rank = n == 1 and 3 or (n <= 3 and 4 or 6)
            seen[d.id] = row; out[#out + 1] = row
        end
    end
end

-- "Near by": the nearest place of the creature lies within NEAR_YARDS of the character or of the current target; a row that
-- is in the group leaves it only beyond FAR_YARDS, so it does not come and go at the border. Without a position there is
-- no such group.
local candidates, isNearNow = {}, {}                         -- rows of accepted quests on the path; {["<step key>:<npc>"] = true}
local origin
local function placesOf(row)
    local step = row.step
    local ids = not row.talk and step.task and step.task.sites
    local world = Q.route and Q.route.world
    return type(ids) == "table" and world and world.sites and ids or nil, step.site
end
local function hasCreature(site, row)
    if type(site.comp) ~= "table" then return not row.source end      -- a place that does not say who lives there
    for _, c in ipairs(site.comp) do if c.key == row.creature then return true end end
    return false
end
-- Yards from a point to the nearest place of the row's creature (somebody to talk to stands at the place of the step), nil
-- when unknown or on another continent.
function M.Yards(row, world, px, py, continent)
    local ids, own = placesOf(row)
    local best
    for i = 1, ids and #ids or 1 do
        local site = own
        if ids then site = world.sites[ids[i]] end
        if site and site.x and site.y and world:Continent(site.zone) == continent and (row.talk or hasCreature(site, row)) then
            local d = (site.x - px) ^ 2 + (site.y - py) ^ 2
            if not best or d < best then best = d end
        end
    end
    return best and math.sqrt(best)
end

-- World, x, y, continent of the character; nil without a position.
function M.Here()
    local world = Q.route and Q.route.world
    if not (world and type(world.PosOnMap) == "function") then return nil end
    local mapID, x, y = A.Position()
    if not (mapID and x) then return nil end
    local px, py, continent = world:PosOnMap(mapID, x, y)
    if not px then return nil end
    return world, px, py, continent
end

local function within(row, limit, world, px, py, continent)
    if not world then return false end
    local d = M.Yards(row, world, px, py, continent)
    if d and d <= limit then return true end
    if not (origin and origin.x) then return false end
    d = M.Yards(row, world, origin.x, origin.y, world:Continent(origin.zone))
    return d ~= nil and d <= limit
end

-- Whether the group would hold other rows now than at the last Build (the slow tick of the window asks it).
function M.NearChanged()
    if #candidates == 0 then return false end
    local world, px, py, continent = M.Here()
    for _, row in ipairs(candidates) do
        local was = isNearNow[row.nearKey] == true
        if within(row, was and FAR_YARDS or NEAR_YARDS, world, px, py, continent) ~= was then return true end
    end
    return false
end

-- The rows near by, each creature once, for an item at most three of its sources.
local function collectNear(steps, seen, out)
    local first, inLog = steps[1], {}
    candidates, origin = {}, first.site
    for i = 2, #steps do
        local step = steps[i]
        if step.kind == "O" and step.quest ~= first.quest then
            if inLog[step.quest] == nil then inLog[step.quest] = A.InLog(step.quest) end
            if inLog[step.quest] then rowsOf(step, {}, candidates) end
        end
    end
    local world, px, py, continent = M.Here()
    local now, sources = {}, {}
    for _, row in ipairs(candidates) do
        row.nearKey = row.step.key .. ":" .. row.npc
        if within(row, isNearNow[row.nearKey] and FAR_YARDS or NEAR_YARDS, world, px, py, continent) then
            now[row.nearKey] = true
            local used = sources[row.step] or 0
            if not seen[row.npc] and not (row.source and used >= 3) then
                seen[row.npc], sources[row.step] = row, used + 1
                out[#out + 1] = row
            end
        end
    end
    isNearNow = now
end

-- ------------------------------------------------------------------ the other objectives and the notes of the step
local function noteRow(glyph, colour, text, tone)
    return {kind = "line", note = true, glyph = glyph, colour = colour, text = text, tone = tone or "textSoft", rank = 2}
end

-- Notes: a full quest log, a level the quest asks for (its kills are left out), what to do on the way before the step, a group quest and who has it too.
local function collectNotes(step, now, out)
    local route = Q.route
    if step.kind == "A" and not now.way and route and route.logUsed and route.logMax and route.logUsed >= route.logMax then
        out[#out + 1] = noteRow("warning", "warning", string.format(L.logFull, route.logUsed, route.logMax))
    end
    if step.missing then out[#out + 1] = noteRow("warning", "warning", string.format(L.missingLevel, step.missing)) end
    for _, ev in ipairs(step.before or {}) do
        local text = Tx.EventText(ev)
        if text and not (now.way and (ev.e == "travel" or ev.e == "hearth")) then      -- the card itself shows the way then
            out[#out + 1] = noteRow(V.EventGlyph(ev), ev.gap and "warning" or "goldDim", text)
        end
    end
    local heavy, with = V.Heavy(step.quest), NS.Group.Short(step.quest)
    if (heavy or with) and not now.way then
        local text = heavy and (heavy == "dungeon" and L.dungeonQuest or L.groupQuest) or nil
        if with then text = text and (text .. ", " .. with) or with end
        out[#out + 1] = noteRow(heavy == "dungeon" and "dungeon" or "group", heavy and "warning" or "accentBlue", text)
    end
end

-- The objectives of the quest of the step, without the one the card shows. A creature of an open one is a target to click
-- when its step is in the path in this zone; before the quest is accepted they are a preview, no progress.
local function collectGoals(steps, now, model, seen, targets)
    local step = steps[1]
    if now.way or not step.quest then return end
    local goals = Q.Goals(step.quest) or {}
    -- the verb stands before the plain name of the target; a line of the game's own says it itself
    local function verbOf(g, text) return g.target and text == Tx.TargetName(g.target) and V.ListVerb(g.act) or nil end
    if step.kind == "A" and goals[1] and not goals[1].accepted then
        for _, g in ipairs(goals) do
            local text = Tx.GoalName(g)
            model.preview[#model.preview + 1] = {kind = "line", preview = true, glyph = g.act or "goal", colour = "dim", tone = "textSoft",
                verb = verbOf(g, text), text = text, count = g.need and g.need > 1 and tostring(g.need) or nil}
        end
        return
    end
    local open = 0
    for _, g in ipairs(goals) do if not g.finished then open = open + 1 end end
    if step.kind == "T" and #goals > 0 and open == 0 then
        local row = noteRow("check", "success", L.allGoalsDone)
        model.goals[#model.goals + 1] = row
        return
    end
    local lines, byObj = {}, {}
    for _, o in ipairs(A.QuestObjectives(step.quest)) do lines[o.index] = o.text end
    for i = 2, #steps do
        if steps[i].quest == step.quest and steps[i].kind == "O" then byObj[steps[i].obj] = steps[i] end
    end
    for _, g in ipairs(goals) do
        if not (step.kind == "O" and g.index == step.obj) then
            local other = byObj[g.index]
            local here = other and not (step.site and other.site and other.site.zone ~= step.site.zone)
            local before = #model.goals
            if targets and here and not g.finished then rowsOf(other, seen, model.goals) end
            if #model.goals == before or model.goals[#model.goals].source then       -- no creature of its own: a line
                local count
                if g.need and g.need > 1 then count = (g.finished and g.need or math.min(g.done or 0, g.need)) .. "/" .. g.need end
                local text = Tx.GoalName(g, lines[g.index])
                table.insert(model.goals, before + 1, {kind = "line", key = step.quest .. "O" .. g.index, glyph = g.finished and "check" or g.act or "goal",
                    colour = g.finished and "success" or "dim", tone = g.finished and "dim" or "textSoft",
                    verb = not g.finished and verbOf(g, text) or nil, text = text, count = count, rank = g.finished and 5 or 3})
            end
        end
    end
end

-- ------------------------------------------------------------------ the model
-- The first step that reaches the next full level: its place in the path, the level, seconds from now; nil without data.
function M.NextLevel(steps, level)
    for j, step in ipairs(steps) do
        if step.level and step.level >= level + 1 then
            if not step.at then return nil end
            return j, level + 1, step.at
        end
    end
    return nil
end

-- nil when the path is empty. now = V.Card with {entry, way, npc (creature or NPC of the card)}; goals, near = rows
-- {kind = "target" (creature to click) | "line"}; next = entries {step}; preview = objectives of a quest not accepted yet.
function M.Build()
    local steps = Q.Steps()
    local first = steps[1]
    if not first then return nil end
    local way = first.lead ~= nil or nil
    local now = V.Card(first, way)
    now.way, now.entry = way, {step = first, way = way}
    local targets = not (Q.db and Q.db.ui and Q.db.ui.targetsShown == false)
    local model = {now = now, steps = steps, goals = {}, near = {}, next = {}, preview = {}}
    local seen = {}
    if not way then
        local npc
        if first.kind == "A" or first.kind == "T" then
            npc, now.talk = npcOf(first.site and first.site.who), true
        else
            npc = npcOf(first.task and first.task.target)
            now.talk = now.type == "talk" or nil
        end
        now.npcName = npc and Tx.TargetName({"n", npc}) or nil
        if npc and now.npcName and targets then now.npc = npc; seen[npc] = now end
        if first.kind == "O" and targets then
            rowsOf(first, seen, model.goals)
            if model.goals[1] then model.goals[1].rank = 1 end
        end
    end
    collectNotes(first, now, model.goals)
    collectGoals(steps, now, model, seen, targets)
    model.items = collectItems(steps, now)
    candidates = {}
    if targets and not way and first.kind ~= "R" then collectNear(steps, seen, model.near) end
    -- the coming steps without those that stand above as an objective of the quest or as a target near by, also when that
    -- group is folded or cut: no step is there twice
    local above = {}
    for _, row in ipairs(model.goals) do if row.key then above[row.key] = true end end
    for _, row in ipairs(model.near) do above[row.step.key] = true end
    for i = way and 1 or 2, #steps do
        local step = steps[i]
        if not (step.kind == "O" and above[step.key]) then model.next[#model.next + 1] = {step = step} end
    end
    return model
end

-- One coming step as a row; `before` = the entry above it.
function M.NextRow(entry, before, model, tall)
    local step, now = entry.step, model.now
    local place, above = V.Site(entry), V.Site(before)
    local kind = V.Type(step)
    local row = {entry = entry, type = kind, verb = V.StepVerb(step), title = V.Title(step), count = V.Count(step), tall = tall,
        with = NS.Group.Short(step.quest),
        zone = place and above and place.zone and above.zone and place.zone ~= above.zone and Tx.ZoneName(place.zone) or nil,
        apart = before ~= now.entry and not V.Together(before.step, step)}
    row.detail = V.Detail(step)
    local at, start = step.at, now.entry.step.at
    if tall and at and start and at - start >= 30 then row.time = string.format("+%d min", math.floor((at - start) / 60 + 0.5)) end
    row.tall = tall and (row.detail ~= nil or row.with ~= nil) or nil                    -- nothing for the second line: one line
    return row
end

-- ------------------------------------------------------------------ layout
local function textOf(row) return row.name or row.text or row.title end

-- The rows a group shows when it has room for `room` of them: by rank, but in the order of the list. Returns shown, hidden.
local function pick(rows, room)
    if room >= #rows then return rows, {} end
    local order = {}
    for i, row in ipairs(rows) do order[i] = {row = row, i = i, rank = row.rank or 3} end
    table.sort(order, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.i < b.i
    end)
    local keep = {}
    for i = 1, math.max(0, room) do keep[order[i].row] = true end
    local shown, hidden = {}, {}
    for _, row in ipairs(rows) do
        local list = keep[row] and shown or hidden
        list[#list + 1] = row
    end
    return shown, hidden
end

-- Puts rows into the slots of before the fight: a row takes the slot whose button does the same, the others the free ones.
-- Returns the rows that found no slot.
local function assign(slots, rows)
    local taken = {}
    for _, slot in ipairs(slots) do
        for _, row in ipairs(rows) do
            if not taken[row] and (row.npc or row.id) == slot.id then slot.row, slot.fits, taken[row] = row, true, true; break end
        end
    end
    local left = {}
    for _, row in ipairs(rows) do if not taken[row] then left[#left + 1] = row end end
    local i = 1
    for _, slot in ipairs(slots) do
        if not slot.row and left[i] then slot.row = left[i]; i = i + 1 end
    end
    local out = {}
    for n = i, #left do out[#out + 1] = left[n] end
    return out
end

local function copySlots(fixed, group)
    local out = {}
    for _, s in ipairs(fixed.slots) do
        if s.group == group then
            out[#out + 1] = {group = group, id = s.id, x = s.x, y = s.y, w = s.w, h = s.h, wide = s.wide, fits = false}
        end
    end
    return out
end

-- A creature as a plain line: in combat, when there is no slot for it.
local function asLine(row)
    if row.kind == "line" then return row end
    return {kind = "line", glyph = row.type, colour = "dim", tone = "textSoft", verb = row.verb, text = row.name, count = row.count}
end

-- What a quest not accepted yet asks for, in one line.
local function previewRow(rows)
    local first = rows[1]
    return {kind = "line", preview = true, glyph = first.glyph, colour = "dim", tone = "textSoft",
        text = string.format(L.afterAcceptOne, (first.count and first.count .. " " or "") .. first.text),
        count = #rows > 1 and "+" .. (#rows - 1) or nil}
end

-- One try with the numbers of p: goals, near (rows; nil = folded), next, previewLine, merged, tight, lines (of the title).
local function compose(model, o, p)
    local spec, fixed, width, now = o.spec, o.fixed, o.width, model.now
    local r = {width = width, cells = {}, slots = {}, hidden = {goals = {}, near = {}, next = {}}, p = p, now = now}
    local cells, slots = r.cells, r.slots
    local inner = width - 2 * G.pad
    local function cell(kind, y, h, fields)
        local c = fields or {}
        c.kind, c.y, c.h = kind, y, h
        cells[#cells + 1] = c
        return c
    end
    local function slot(group, id, x, y, w, h, row)
        local s = {group = group, id = id, x = x, y = y, w = w, h = h, row = row, fits = true}
        slots[#slots + 1] = s
        return s
    end

    -- the head and the card; in combat both keep the height they had
    r.compactHead = p.tight or spec.compactHead or false
    r.top = r.compactHead and G.top + G.xp or G.top + G.meta + G.xp
    r.squareY = p.tight and G.tightY or G.squareY
    r.titleLines = p.lines
    r.third = now.need ~= nil and now.need > 1 or now.place ~= nil
    r.thirdY = r.squareY + 12 + G.title * p.lines + (p.tight and 1 or G.small)
    r.cardHead = math.max(r.squareY + G.square, r.thirdY + (r.third and G.third or 0)) + (p.tight and G.tightUnder or G.under)
    if fixed and fixed.cardHead then r.cardHead = fixed.cardHead end
    if fixed then
        for _, s in ipairs(copySlots(fixed, "lead")) do
            s.fits = now.npc == s.id
            s.row = now
            slots[#slots + 1] = s
        end
    elseif now.npc then
        slot("lead", now.npc, G.pad, r.top + r.squareY, G.square, G.square, now)
    end
    local y = r.top + r.cardHead

    -- the use items: the one of the task in full with its target, the others as squares at its right
    local function itemCell(item, x, top, w, wide)
        cell("item", top, G.item, {x = x, w = w, wide = wide, row = item})
    end
    local loose = {}
    local fixedItems = fixed and copySlots(fixed, "item") or {}
    if fixed then
        loose = assign(fixedItems, model.items)
        for _, s in ipairs(fixedItems) do
            slots[#slots + 1] = s
            if s.row then itemCell(s.row, s.x, s.y, s.w, s.wide) end
        end
    else
        loose = model.items
    end
    if #fixedItems == 0 and #loose > 0 then
        local main = loose[1].main and loose[1] or (#loose == 1 and loose[1]) or nil
        local step, others = G.item + 4, #loose - (main and 1 or 0)
        local fit = math.max(0, math.floor((inner - (main and 150 or 0)) / step))
        local shown = others <= fit and others or math.max(0, fit - 1)              -- the last place says how many more
        local x = G.pad
        if main then
            local w = inner - (others > 0 and (shown + (shown < others and 1 or 0)) * step or 0)
            itemCell(main, x, y, w, true)
            if main.has and not fixed then slot("item", main.id, x, y, w, G.item, main).wide = true end
            x = x + w + 4
        end
        local names = {}
        for i = main and 2 or 1, #loose do
            if i - (main and 1 or 0) <= shown then
                itemCell(loose[i], x, y, G.item, false)
                if loose[i].has and not fixed then slot("item", loose[i].id, x, y, G.item, G.item, loose[i]) end
                x = x + step
            else
                names[#names + 1] = loose[i]
            end
        end
        if #names > 0 then cell("more", y, G.item, {x = x + 4, w = G.item - 4, n = #names, rows = names}) end
        y = y + G.item + 4
        loose = {}
    end
    for _, s in ipairs(fixedItems) do y = math.max(y, s.y + s.h + 4) end

    -- the other objectives of the quest with the notes: first the creatures to click, then the lines
    local function targetCells(rows, group, top)
        for _, row in ipairs(rows) do
            cell("target", top, G.target, {row = row})
            if not fixed then slot(group, row.npc, G.pad, top, inner, G.target - 2, row) end
            top = top + G.target
        end
        return top
    end
    local goals, rest = pick(model.goals, p.goals)
    r.hidden.goals = rest
    local creatures, plain = {}, {}
    for _, item in ipairs(loose) do                             -- an item for which there is no slot in the fight
        plain[#plain + 1] = {kind = "line", glyph = "use", colour = "dim", tone = "textSoft", text = string.format(L.useOne, item.name)}
    end
    for _, row in ipairs(goals) do
        local list = row.kind == "target" and creatures or plain
        list[#list + 1] = row
    end
    local nearSlots = fixed and copySlots(fixed, "near") or {}
    local spare = {}
    if #model.near == 0 then spare, nearSlots = nearSlots, spare end           -- nothing near any more: room for the card
    local bottom = #nearSlots > 0 and fixed.nearY - G.gap or math.huge          -- the near targets cannot move in combat
    local preview = model.preview
    if fixed then
        local goalSlots = copySlots(fixed, "goal")
        for _, s in ipairs(spare) do goalSlots[#goalSlots + 1] = s end
        creatures = assign(goalSlots, creatures)
        if #goalSlots > 0 or #nearSlots > 0 then                -- the free slots take the lines, one line for the preview
            if #preview > 0 then plain[#plain + 1] = previewRow(preview); preview = {} end
            for i, row in ipairs(creatures) do table.insert(plain, i, asLine(row)) end
            creatures = {}
        end
        for _, s in ipairs(goalSlots) do
            slots[#slots + 1] = s
            if s.row then cell("target", s.y, G.target, {row = s.row})
            elseif plain[1] then
                s.row = table.remove(plain, 1)
                cell("line", s.y + 2, G.line, {row = s.row})
            end
            y = math.max(y, s.y + G.target)
        end
    end
    if not p.merged then
        local start = y
        if bottom < math.huge then                              -- what fits above them
            local fit = math.max(0, math.floor((bottom - y) / G.line))
            if #plain + math.min(1, #rest) > fit then
                local lines = plain
                plain = {}
                for i, row in ipairs(lines) do
                    local list = i < fit and plain or rest
                    list[#list + 1] = row
                end
            end
            if fit == 0 and #rest > 0 then                      -- no line free: beside the heading of the near targets
                cell("more", fixed.nearY, G.heading, {group = "goals", rows = rest, right = true})
            end
        end
        y = targetCells(creatures, "goal", y)
        if y > r.top + r.cardHead and bottom == math.huge and (#plain > 0 or #preview > 0) then y = y + G.small end
        for _, row in ipairs(plain) do cell("line", y, G.line, {row = row}); y = y + G.line end
        if #preview > 0 and p.preview > 0 then
            if p.previewLine then
                cell("line", y, G.line, {rows = preview, row = previewRow(preview)}); y = y + G.line
            else
                cell("caption", y, G.line, {text = L.afterAccept}); y = y + G.line
                for i, row in ipairs(preview) do
                    if i <= p.preview then cell("line", y, G.line, {row = row}); y = y + G.line
                    else rest[#rest + 1] = row end
                end
            end
        elseif #preview > 0 then
            for _, row in ipairs(preview) do rest[#rest + 1] = row end
        end
        local all = o.all and o.all.goals
        if bottom < math.huge and bottom - y < G.line then all = nil
        elseif #rest > 0 or (all and p.canFoldGoals) then
            if y == start and y > r.top + r.cardHead then y = y + G.small end
            cell("more", y, G.line, {group = "goals", rows = rest, less = #rest == 0}); y = y + G.line
        end
        if y > start then y = y + 5 elseif y > r.top + r.cardHead then y = y + G.small end
    else
        for _, row in ipairs(model.preview) do rest[#rest + 1] = row end
    end
    r.cardHeight = y - r.top

    -- targets of other quests near by
    if #nearSlots > 0 then
        local left = assign(nearSlots, model.near)
        cell("heading", fixed.nearY, G.heading, {group = "near", open = true, rows = model.near})
        y = fixed.nearY + G.heading
        for _, s in ipairs(nearSlots) do
            slots[#slots + 1] = s
            if s.row then cell("target", s.y, G.target, {row = s.row}) end
            y = math.max(y, s.y + G.target)
        end
        r.nearY, r.hidden.near = fixed.nearY, left
        if #left > 0 then cell("more", y, G.line, {group = "near", rows = left}); y = y + G.line end
    elseif #model.near > 0 and not p.merged then
        y = y + G.gap
        cell("heading", y, G.heading, {group = "near", open = p.near ~= nil, rows = model.near})
        r.nearY = y
        y = y + G.heading
        if p.near then
            local shown, hidden = pick(model.near, p.near)
            r.hidden.near = hidden
            y = targetCells(shown, "near", y)
            if #hidden > 0 or (o.all and o.all.near and #model.near > spec.near) then
                cell("more", y, G.line, {group = "near", rows = hidden, less = #hidden == 0}); y = y + G.line
            end
        else
            r.hidden.near = model.near
        end
    elseif p.merged then
        r.hidden.near = model.near
    end

    local list = model.next
    r.list = list
    if o.collapsed then
        r.height = y + 2
        return r
    end
    local offset = math.max(0, math.min(o.offset or 0, #list - 1))
    if not o.limit then offset = math.max(0, math.min(offset, #list - p.next)) end
    r.offset = offset
    local count = math.min(p.next, #list - offset)
    for i, entry in ipairs(list) do
        if i <= offset or i > offset + count then r.hidden.next[#r.hidden.next + 1] = entry end
    end
    if p.merged then                                            -- one line for all that has no room
        local rows = {}
        for _, group in ipairs({r.hidden.goals, r.hidden.near}) do for _, row in ipairs(group) do rows[#rows + 1] = row end end
        cell("foot", y, G.third, {rows = r.hidden.next, others = rows, total = #model.steps})
        r.cardHeight, r.height = y - r.top, y + G.third
        return r
    end
    y = y + G.gap
    if count > 0 then
        local head = cell("heading", y, G.heading, {group = "next"})
        y = y + G.heading
        for i = 1, count do
            local entry = list[offset + i]
            local row = M.NextRow(entry, list[offset + i - 1] or now.entry, model, spec.tall)
            if row.zone and i == 1 then head.zone, row.zone = row.zone, nil
            elseif row.zone then cell("zone", y, G.zone, {text = row.zone}); y = y + G.zone end
            if i == 1 or row.zone then row.apart = false end
            local h = row.tall and G.tall or G.row
            cell("next", y, h, {row = row}); y = y + h
        end
    end
    cell("foot", y, G.foot, {rows = r.hidden.next, total = #model.steps, open = o.more == true})
    r.height = y + G.foot
    return r
end

-- o = {width, density, limit (height of the player's own or nil), nearOpen (his choice or nil), more, collapsed, offset,
-- all = {goals, near} (opened with "+N more"), titleLines (function: lines the name needs in a width), screen (height above the lower
-- edge of the screen, in combat), fixed (the last layout before the fight, or M.NOTHING)}.
M.NOTHING = {slots = {}, p = {}, titleLines = 2}

function M.Layout(model, o)
    local spec = M.SPECS[o.density] or M.SPECS.standard
    o.spec = spec
    local all, fixed = o.all or {}, o.fixed
    local function room(rows, limit) return #rows <= limit + 1 and #rows or limit end    -- one row more instead of "+1"
    local notes, sources = 0, 0
    for _, row in ipairs(model.goals) do
        if row.note then notes = notes + 1 end
        if row.source then sources = sources + 1 end
    end
    local wanted = math.min(room(model.goals, spec.goals + notes), #model.goals - math.max(0, sources - spec.sources))
    if wanted == #model.goals - 1 then wanted = #model.goals end
    local open = o.nearOpen
    if open == nil then open = spec.nearOpen == true end
    if o.limit and o.more then o.limit = nil end
    local p = {goals = wanted, preview = room(model.preview, spec.goals), previewLine = spec.previewLine,
        near = open and room(model.near, spec.near) or nil, lines = 1,
        next = o.limit and M.MAX_ROWS or (o.more and M.MORE_ROWS or spec.next)}
    -- the name in one line or two; one with a word longer than the line cannot wrap: one line that ends with "..."
    local lines, broken = 1, false
    if o.titleLines then lines, broken = o.titleLines(o.width - G.textX - G.pad) end
    p.lines = broken and 1 or math.min(2, lines)
    p.canFoldGoals = wanted < #model.goals or p.preview < #model.preview or (spec.previewLine and #model.preview > 1) or o.limit ~= nil
    if all.goals then p.goals, p.preview, p.previewLine = #model.goals, #model.preview, false end
    if all.near then p.near = #model.near end
    if fixed then p.lines, p.tight, p.merged = math.min(p.lines, fixed.titleLines), fixed.p.tight, fixed.p.merged end
    p.next = math.min(p.next, #model.next)
    local r = compose(model, o, p)
    local limit = o.limit or o.screen
    while limit and r.height > limit do
        if p.next > 0 and not o.collapsed then p.next = p.next - 1
        elseif fixed then break                                                 -- the rest stands still in combat
        elseif p.near and not all.near then p.near = p.near > 1 and p.near - 1 or nil
        elseif #model.preview > 1 and not p.previewLine and not all.goals then p.previewLine = true
        elseif p.goals > 0 and not all.goals then p.goals = p.goals - 1
        elseif p.preview > 0 and not all.goals then p.preview = 0
        elseif not p.merged and not (all.goals or all.near) then p.merged = true
        elseif not p.tight then p.tight = true
        elseif p.lines > 1 then p.lines = 1
        else break end
        r = compose(model, o, p)
    end
    -- the distances have one column in all target rows: a row without a place must not put its chance there
    local far = false
    for _, c in ipairs(r.cells) do far = far or (c.kind == "target" and V.Place(c.row.step) ~= nil) end
    for _, c in ipairs(r.cells) do if c.kind == "target" then c.far = far end end
    return r
end

M.TextOf = textOf
