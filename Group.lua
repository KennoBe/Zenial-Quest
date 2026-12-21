local _, NS = ...
-- Who has the quests of the next steps (stage 9 of the plan): the shared quest logs come from ZENIAL Community through
-- CommunityBridge.lua, this file compares them with the path. It only shows: nothing is sent, nobody is invited by
-- itself. Off unless switched on (ui.groupHints); without Community everything here is empty.
local Q, B = NS.Quest, NS.Community
local G = {}
NS.Group = G

G.SCAN_STEPS = 15           -- how far the look ahead goes

-- Pure: steps of the path, partners {{key, name, level, free, inGroup, mapID, quests}}, the own map, heavy(qid) = the
-- quest is easier in a group (elite, dungeon). Returns {byQuest = {[qid] = {partner, ...}}, card = {quest, index,
-- partners} or nil}: the partners of a quest with the own group first, then free ones, those on the same map before
-- the rest; the card is the first heavy quest that somebody free or already in the group has.
function G.Build(steps, partners, mapID, heavy)
    local out = {byQuest = {}}
    local holders = {}
    for _, p in ipairs(partners) do
        local entry = {key = p.key, name = p.name, level = p.level, free = p.free, inGroup = p.inGroup,
            near = mapID ~= nil and p.mapID == mapID}
        for _, qid in ipairs(p.quests) do
            holders[qid] = holders[qid] or {}
            holders[qid][#holders[qid] + 1] = entry
        end
    end
    for i = 1, math.min(#steps, G.SCAN_STEPS) do
        local qid = steps[i].quest
        local list = qid and holders[qid]
        if list and not out.byQuest[qid] then
            table.sort(list, function(a, b)
                if a.inGroup ~= b.inGroup then return a.inGroup end
                if a.free ~= b.free then return a.free end
                if a.near ~= b.near then return a.near end
                if a.name ~= b.name then return a.name < b.name end
                return a.key < b.key
            end)
            out.byQuest[qid] = list
            if not out.card and heavy and heavy(qid) and (list[1].free or list[1].inGroup) then
                out.card = {quest = qid, index = i, partners = list}
            end
        end
    end
    return out
end

local EMPTY = {byQuest = {}}
local cache

local function on() return Q.db and Q.db.ui and Q.db.ui.groupHints == true end

local function heavy(qid)
    local world = Q.route and Q.route.world
    local quest = world and world.quests[qid]
    return quest ~= nil and (quest.type or 0) ~= 0
end

local function current()
    if not on() then return EMPTY end
    if cache then return cache end
    local steps, ids, seen = Q.Steps(), {}, {}
    for i = 1, math.min(#steps, G.SCAN_STEPS) do
        local qid = steps[i].quest
        if qid and not seen[qid] then seen[qid] = true; ids[#ids + 1] = qid end
    end
    if #ids == 0 or not B.Available() then cache = EMPTY; return cache end
    cache = G.Build(steps, B.Holders(ids), (NS.Adapter.Position()), heavy)
    return cache
end

-- Partners of a quest of the next steps ({} when nobody), and the one card for an elite, group or dungeon quest.
function G.Of(qid) return qid and current().byQuest[qid] or {} end
function G.Card() return current().card end

-- "Krom" or "Krom +2"; nil when nobody has the quest.
function G.Short(qid)
    local list = G.Of(qid)
    if #list == 0 then return nil end
    return #list == 1 and list[1].name or (list[1].name .. " +" .. (#list - 1))
end

-- One line about a partner: "Krom, Stufe 12, in deiner Gruppe".
function G.Line(p)
    local L = NS.Labels
    local state = p.inGroup and L.partnerGrouped or (not p.free and L.partnerBusy) or (p.near and L.partnerNear) or nil
    return p.name .. ", " .. string.format(L.level, p.level) .. (state and (", " .. state) or "")
end

local function refresh()
    cache = nil
    if not on() or Q.status ~= "ready" then return end
    if NS.UI and NS.UI.RefreshStepBar then NS.UI.RefreshStepBar() end
    if NS.UI and NS.UI.RefreshPath then NS.UI.RefreshPath() end
end
-- The switch in the settings.
function G.SetShown(value)
    Q.db.ui.groupHints = value and true or false
    cache = nil
    if value then B.OnChange(refresh) end
    if NS.UI and NS.UI.RefreshStepBar then NS.UI.RefreshStepBar() end
end

-- Registered before the interface: the path changed, so the next question compares anew. Community is asked to report
-- changes only while the hints are on (its look runs every 5 s only with a listener).
Q.OnChange(function()
    cache = nil
    if on() then B.OnChange(refresh) end
end)
