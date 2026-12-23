local _, NS = ...
-- What a step looks like, in one place for the step window, the path window and the map: its type with a symbol
-- (Media/Steps.tga), the action, the name, the line under it, its place, a drop chance as text. Display only: nothing here plans, clicks or creates frames.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th = NS.Theme
local V = {}
NS.View = V

-- ------------------------------------------------------------------ symbols
local ATLAS, GRID = "Interface\\AddOns\\ZenialQuest\\Media\\Steps.tga", 4
-- order of the cells in _dev/tools/generate_quest_steps.py
local CELLS = {accept = 0, turnin = 1, kill = 2, collect = 3, use = 4, talk = 5, explore = 6, ship = 7, zeppelin = 8, fly = 9,
    hearth = 10, useitem = 4, grind = 11, dungeon = 12, skip = 13, group = 14, more = 15}

function V.SetGlyph(texture, name, colorKey, alpha)
    if name == "chevronUp" then                                  -- the shared arrow down, upside down
        Th.SetIcon(texture, "chevronDown", colorKey, alpha)
        local c = Th.IconSpec("chevronDown").texCoord
        texture:SetTexCoord(c[1], c[2], c[4], c[3])
        return true
    end
    if name == "goal" then name = "dot" end                      -- an objective of an unknown kind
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
-- Type of a step: what the player does there. The action of an objective comes from the logic (task.act); "goal" when
-- nothing says it (reputation, a spell): then no verb and no symbol is guessed.
function V.Type(step)
    if step.kind == "R" then return step.transport and step.transport.kind == "z" and "zeppelin" or "ship" end
    if step.kind == "G" then return "grind" end
    if step.kind == "T" then return "turnin" end
    if step.kind == "A" then return step.task and step.task.unit == "item" and "collect" or "accept" end
    return step.task and step.task.act or "goal"
end

-- Type of the transport before a step.
function V.WayType(step)
    local lead = step.lead
    if lead.kind == "H" then return "hearth" end
    if lead.kind == "R" then return lead.transport == "z" and "zeppelin" or "ship" end
    return "fly"
end

-- The verb in front of a name in a list, only where the symbol alone does not say it.
local SAID = {accept = true, turnin = true, kill = true, grind = true, ship = true, zeppelin = true, goal = true}
function V.ListVerb(kind) return kind and not SAID[kind] and Tx.Verb(kind) or nil end
function V.StepVerb(step)
    local kind = V.Type(step)
    if step.kind == "A" and kind == "collect" then return L.startItem end
    return V.ListVerb(kind)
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
-- Three places, never mixed: V.Way = where the transport to the step starts (flight master, harbour), nil without one or
-- when there is nothing to walk to (hearthstone); V.Place = the place of the step itself; V.Now = where to go now. The
-- interface works with entries {step, way}: `way` means the transport before the step, else the step itself.
function V.Way(step) return step and step.lead and step.lead.site or nil end
function V.Place(step) return step and step.site or nil end
function V.Now(step)
    if step and step.lead then return step.lead.site end
    return step and step.site or nil
end
function V.Site(entry)
    if not entry then return nil end
    if entry.way then return V.Way(entry.step) end
    return V.Place(entry.step)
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
    local view = {type = V.WayType(step), verb = L.flyVerb, site = lead.site, step = step, lead = lead}
    if lead.kind == "H" then
        view.verb, view.title = L.hearthVerb, Tx.InnName(lead.to)
    elseif lead.kind == "R" then
        view.verb = lead.transport == "z" and L.zeppelinVerb or L.shipVerb
        view.title = lead.to and lead.to.zone and Tx.ZoneName(lead.to.zone) or "?"
        view.place = lead.site and string.format(L.departure, Tx.ZoneName(lead.site.zone))
    else
        view.title = Tx.FlightName(lead.to)
        view.place = lead.from and string.format(L.departure, Tx.FlightName(lead.from))
    end
    return view
end

-- What the card says about a step, or about the transport before it (way): {type, verb, forQuest (quest an objective
-- belongs to), title, place (line under the title, nil when arrow and distance say enough), site, have, need, step,
-- lead}. A step whose way starts with a transport comes as two entries: first the transport, then the step.
function V.Card(step, way)
    if way and step.lead then return travelView(step.lead, step) end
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
        if kind == "goal" then                                           -- what the game's log calls it
            for _, o in ipairs(A.QuestObjectives(step.quest)) do
                if o.index == step.obj then view.title = Tx.GoalName({}, o.text) end
            end
        end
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

-- ------------------------------------------------------------------ drop chance
-- How often a source ("n123") drops the item of an objective: value 0..1, "known" | "estimated"; nil when unknown. The
-- planner's own assumptions (task.yields) are never shown.
function V.Chance(task, key)
    local c = task and task.chance and task.chance[key]
    if type(c) ~= "table" or type(c[1]) ~= "number" then return nil end
    return c[1], c[2]
end

-- The chance as text: "48 %", "etwa 35 %", "unter 1 %"; nil when unknown.
function V.ChanceText(value, kind)
    if not value then return nil end
    if value < 0.01 then return string.format(L.chanceTiny) end
    local percent = math.min(100, math.floor(value * 100 + 0.5))
    return string.format(kind == "known" and L.chance or L.chanceAbout, percent)
end

-- The same as a line of a tooltip.
function V.ChanceLine(value, kind)
    if not value then return L.chanceUnknown end
    if kind == "known" then return string.format(L.chanceKnown, V.ChanceText(value, kind)) end
    return string.format(L.chanceGuess, V.ChanceText(value, kind))
end

-- ------------------------------------------------------------------ steps in a list
-- Name of a step in a list; the verb stands before it (V.ListVerb) or the symbol says it.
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
