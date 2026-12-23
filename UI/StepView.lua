local _, NS = ...
-- What a step looks like, in one place for the step window, the path window and the map: its type with a symbol
-- (Media/Steps.tga), the action, the name, the line under it. Display only: nothing here plans, clicks or creates frames.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th = NS.Theme
local V = {}
NS.View = V

-- ------------------------------------------------------------------ symbols
local ATLAS, GRID = "Interface\\AddOns\\ZenialQuest\\Media\\Steps.tga", 4
-- order of the cells in _dev/tools/generate_quest_steps.py
local CELLS = {accept = 0, turnin = 1, kill = 2, collect = 3, use = 4, talk = 5, explore = 6, ship = 7, zeppelin = 8, fly = 9,
    hearth = 10, grind = 11, dungeon = 12, skip = 13, group = 14, more = 15}

function V.SetGlyph(texture, name, colorKey, alpha)
    if name == "chevronUp" then                                  -- the shared arrow down, upside down
        Th.SetIcon(texture, "chevronDown", colorKey, alpha)
        local c = Th.IconSpec("chevronDown").texCoord
        texture:SetTexCoord(c[1], c[2], c[4], c[3])
        return true
    end
    local cell = CELLS[name]
    if not cell then return Th.SetIcon(texture, name, colorKey, alpha) end       -- one of the shared atlas
    local column, row = cell % GRID, math.floor(cell / GRID)
    texture:SetTexture(ATLAS)
    texture:SetTexCoord(column / GRID, (column + 1) / GRID, row / GRID, (row + 1) / GRID)
    texture.zenialIconName = name
    Th.Tint(texture, "SetVertexColor", colorKey or "textSoft", alpha)
    return true
end

-- ------------------------------------------------------------------ types
local UNIT_TYPE = {kill = "kill", item = "collect", object = "use", use = "use", explore = "explore"}

-- An objective the data calls "kill" and the planner "use" is a friendly NPC to speak to.
local function isTalk(step)
    if step.kind ~= "O" or not step.task or step.task.unit ~= "use" then return false end
    local data = Q.Data()
    local rec = data and data.quests[step.quest]
    local o = rec and rec.o and rec.o[step.obj]
    return o ~= nil and o.t == "kill"
end

function V.Type(step)
    if step.kind == "R" then return step.transport and step.transport.kind == "z" and "zeppelin" or "ship" end
    if step.kind == "G" then return "grind" end
    if step.kind == "T" then return "turnin" end
    if step.kind == "A" then return step.task and step.task.unit == "item" and "collect" or "accept" end
    if isTalk(step) then return "talk" end
    return step.task and UNIT_TYPE[step.task.unit] or "use"
end

-- Symbol of an event before a step (Route step.before).
local EVENT_GLYPH = {grind = "grind", travel = "fly", hearth = "hearth", flightpoint = "fly", bind = "hearth"}
function V.EventGlyph(ev) return ev.gap and "warning" or EVENT_GLYPH[ev.e] or "info" end

-- Kind of group quest: "dungeon", "group" or nil.
function V.Heavy(qid)
    local world = Q.route and Q.route.world
    local quest = qid and world and world.quests and world.quests[qid]
    local kind = quest and quest.type or 0
    if kind == 0 then return nil end
    return kind == 81 and "dungeon" or "group"
end

-- ------------------------------------------------------------------ places
-- Where the player has to go now: the flight master or harbour when the way starts there, else the step itself; nil
-- when there is no place (hearthstone, unknown).
function V.Goal(step)
    if not step then return nil end
    if step.lead then return step.lead.site end
    return step.site
end

local function atHand(site)
    local map = A.MapOfZone(Q.Data(), site.zone)
    return map ~= nil and map == (A.Position())
end

-- Zone of a site when the player is not on its map, nil when he is (then arrow and distance are enough).
local function elsewhere(site)
    if not (site and site.zone) or atHand(site) then return nil end
    return Tx.ZoneName(site.zone)
end

-- ------------------------------------------------------------------ the current step
local function travelView(lead, step)
    local view = {type = "fly", verb = L.flyVerb, site = lead.site, step = step, lead = lead}
    if lead.kind == "H" then
        view.type, view.verb, view.title = "hearth", L.hearthVerb, Tx.InnName(lead.to)
    elseif lead.kind == "R" then
        view.type = lead.transport == "z" and "zeppelin" or "ship"
        view.verb = lead.transport == "z" and L.zeppelinVerb or L.shipVerb
        view.title = lead.to and lead.to.zone and Tx.ZoneName(lead.to.zone) or "?"
        view.place = lead.site and string.format(L.departure, Tx.ZoneName(lead.site.zone))
    else
        view.title = Tx.FlightName(lead.to)
        view.place = lead.from and string.format(L.departure, Tx.FlightName(lead.from))
    end
    return view
end

-- What the card of the current step says: {type, verb, forQuest (quest an objective belongs to), title, place (line
-- under the title, nil when arrow and distance say enough), site, have, need, step, lead}. When the way to the step
-- starts with a flight, the hearthstone or a harbour, the card shows that and the step itself follows in the list.
function V.Card(step)
    if step.lead then return travelView(step.lead, step) end
    local kind = V.Type(step)
    local view = {type = kind, step = step, site = step.site}
    local _, name = Tx.StepParts(step)
    view.title = name
    if step.kind == "R" then
        local to = step.transport and step.transport.to
        view.verb = kind == "zeppelin" and L.zeppelinVerb or L.shipVerb
        view.title = to and Tx.ZoneName(to.zone) or name
        view.place = step.site and string.format(L.departure, Tx.ZoneName(step.site.zone))
    elseif step.kind == "G" then
        local mob = Tx.TargetName(step.task and step.task.target)
        view.verb = L.kill
        view.title = mob or name
        view.place = string.format(L.grindUntil, step.to or 0, math.floor((step.kills or 0) + 0.5))
    elseif step.kind == "O" then
        view.verb = Tx.Verb(kind)
        view.forQuest = Tx.QuestName(step.quest)
        if view.forQuest == name then view.forQuest = nil end           -- no name of its own: the quest is the title
        view.place = elsewhere(step.site)
        view.have, view.need = V.Progress(step)
    else
        view.verb = kind == "collect" and L.startItem or Tx.Verb(kind)
        local detail, zone = Tx.StepDetail(step), elsewhere(step.site)
        view.place = detail and zone and (detail .. ", " .. zone) or detail or zone
    end
    if not step.site then view.place = view.place or L.noPlace end
    return view
end

-- Done and needed of the objective of a step, live from the log, else what the route saw. nil without a count.
function V.Progress(step)
    if step.kind ~= "O" then return nil end
    for i, o in ipairs(A.QuestObjectives(step.quest)) do
        if (o.index or i) == step.obj then
            if o.need <= 0 then return nil end
            return o.finished and o.need or math.min(o.done, o.need), o.need
        end
    end
    if step.need and step.need > 0 then return math.min(step.have or 0, step.need), step.need end
    return nil
end

-- ------------------------------------------------------------------ steps in a list
-- Name and count of a step in a list; the symbol stands for the verb.
function V.Title(step)
    if step.kind == "G" then return Tx.StepTitle(step) end
    local _, name = Tx.StepParts(step)
    return name
end

function V.Count(step)
    local have, need = V.Progress(step)
    if not need or need <= 1 then return nil end
    return have .. "/" .. need
end

-- Whom or what for: the NPC (accept, turn in), the quest (objective).
function V.Detail(step)
    if step.kind == "A" or step.kind == "T" then
        local who = step.site and step.site.who
        return who and Tx.TargetName(who) or nil
    end
    local detail = Tx.StepDetail(step)
    if detail == V.Title(step) then return nil end
    return detail
end

-- Whether two steps in a row belong together: the same quest, or the same NPC.
function V.Together(a, b)
    if not a or not b then return false end
    if a.quest and a.quest == b.quest then return true end
    local x, y = a.site and a.site.who, b.site and b.site.who
    return x ~= nil and y ~= nil and x[1] == y[1] and x[2] == y[2]
end

-- "about 35 min", "about 2:10 h"
function V.About(seconds)
    local minutes = math.max(1, math.floor((seconds or 0) / 60 + 0.5))
    if minutes < 60 then return string.format(L.aboutMin, minutes) end
    return string.format(L.aboutHours, math.floor(minutes / 60), minutes % 60)
end
