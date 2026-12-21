local _, NS = ...
-- Quest lines in the tooltips: over a creature, an object or an item that a step of the current path needs, one line in
-- the ZENIAL gold names the quest and the progress ("Quest: Corrupted Sabercat 3/10"); over an NPC who gives or takes
-- a quest of the path, "Accept: Quest name" or "Turn in: Quest name". Only steps of the path (Q.Steps) count; the
-- progress is read from the quest log when the line is built. Only a line is added: nothing in the game's tables is
-- written, no event is registered. A guid, id or name that the game withholds (issecretvalue) gives no line.
local Q, L, A = NS.Quest, NS.Labels, NS.Adapter
local Th = NS.Theme

local MAX_LINES = 4

local M = {}
NS.Tooltips = M

local index, indexSteps, dirty = nil, nil, true

local function secret(value)
    return type(_G.issecretvalue) == "function" and _G.issecretvalue(value) == true
end

local function enabled()
    return Q.db and Q.db.ui.tooltipLines ~= false and Q.status == "ready"
end

-- ------------------------------------------------------------------ what the path needs
-- {n = {[npc id] = {entry, ...}}, o = {[object id] = ...}, i = {[item id] = ...}}; an entry is {step, role} with the
-- role "accept", "turnin" or "goal". Built again after a change of the path.
local function add(list, kind, id, step, role)
    if type(id) ~= "number" then return end
    local byKind = list[kind]
    if not byKind then return end
    local bucket = byKind[id]
    if not bucket then bucket = {}; byKind[id] = bucket end
    bucket[#bucket + 1] = {step = step, role = role}
end

local function build()
    local steps = Q.Steps()
    local list = {n = {}, o = {}, i = {}}
    for _, step in ipairs(steps) do
        local site, task = step.site, step.task
        if step.kind == "A" or step.kind == "T" then
            local role = step.kind == "A" and "accept" or "turnin"
            local who = site and site.who
            if type(who) == "table" then add(list, who[1], who[2], step, role) end
            if step.kind == "A" and task and task.unit == "item" and type(task.target) == "table" then
                add(list, task.target[1], task.target[2], step, role)     -- quest that starts from an item
            end
        elseif step.kind == "O" then
            local target = task and task.target
            if type(target) == "table" then add(list, target[1], target[2], step, "goal") end
            if type(target) == "table" and target[1] == "i" and type(task.yields) == "table" then
                for key, yield in pairs(task.yields) do                -- the creatures that drop the item
                    local npc = type(key) == "string" and tonumber(key:match("^n(%d+)$"))
                    if npc and type(yield) == "number" and yield > 0 then add(list, "n", npc, step, "goal") end
                end
            end
        end
    end
    index, indexSteps, dirty = list, steps, false
end

-- Done and needed of the objective of a step, live from the log: the game's lines in the order of the data when both
-- lists have the same length (as the planner does), else what the planner saw when it computed the path.
local function progress(step)
    local qid = step.quest
    local objs = qid and A.QuestObjectives(qid) or {}
    local wanted = step.task and step.task.quest and step.task.quest.objs
    if #objs > 0 and wanted and #objs == #wanted and step.obj and objs[step.obj] then
        local o = objs[step.obj]
        return o.done, o.need, o.finished
    end
    return step.have, step.need, false
end

local function lineOf(entry)
    local step = entry.step
    local quest = NS.Texts.QuestName(step.quest)
    if not quest or secret(quest) then return nil end
    if entry.role == "accept" then return L.accept .. ": " .. quest end
    if entry.role == "turnin" then return L.turnin .. ": " .. quest end
    local done, need, finished = progress(step)
    if finished or (need and need > 0 and done and done >= need) then return nil end     -- this objective is done
    local name = NS.Texts.TargetName(step.task.target)
    local text = name and (quest .. ": " .. name) or quest
    if need and need > 1 then text = string.format("%s %d/%d", text, done or 0, need) end
    return text
end

-- Adds the lines for a thing of the given kind ("n", "o" or "i") and id to the tooltip; true when it added one.
local function addLines(tooltip, kind, id)
    if not enabled() or type(id) ~= "number" then return false end
    if dirty or indexSteps ~= Q.Steps() then build() end
    local bucket = index[kind] and index[kind][id]
    if not bucket then return false end
    local added = 0
    for _, entry in ipairs(bucket) do
        if added >= MAX_LINES then break end
        local text = lineOf(entry)
        if text then
            tooltip:AddLine(text, Th.PaletteColor("gold"))
            added = added + 1
        end
    end
    return added > 0
end

-- ------------------------------------------------------------------ guids
-- "Creature-0-x-x-x-<id>-<spawn>" (also Vehicle) is a creature, "GameObject-0-x-x-x-<id>-<spawn>" an object.
function M.ThingOfGuid(guid)
    if secret(guid) or type(guid) ~= "string" then return nil end
    local kind, id = string.match(guid, "^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    id = tonumber(id)
    if not id then return nil end
    if kind == "Creature" or kind == "Vehicle" then return "n", id end
    if kind == "GameObject" then return "o", id end
    return nil
end

-- ------------------------------------------------------------------ hooks
local function onUnit(tooltip, data)
    if tooltip ~= _G.GameTooltip or type(data) ~= "table" then return end
    local kind, id = M.ThingOfGuid(data.guid)
    if kind then addLines(tooltip, kind, id) end
end

local function onObject(tooltip, data)
    if tooltip ~= _G.GameTooltip or type(data) ~= "table" then return end
    local kind, id = M.ThingOfGuid(data.guid)
    if kind then addLines(tooltip, kind, id)
    elseif not secret(data.id) and type(data.id) == "number" then addLines(tooltip, "o", data.id) end
end

local function onItem(tooltip, data)
    if tooltip ~= _G.GameTooltip or type(data) ~= "table" then return end
    local id = data.id
    if secret(id) or type(id) ~= "number" then return end
    addLines(tooltip, "i", id)
end

local function safely(fn)
    return function(...) pcall(fn, ...) end
end

-- Older tooltips without tooltip data: the unit and item scripts of GameTooltip.
local function hookScripts()
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.HookScript) ~= "function" then return end
    pcall(tip.HookScript, tip, "OnTooltipSetUnit", safely(function(self)
        local _, unit = self:GetUnit()
        if not unit or secret(unit) then return end
        local kind, id = M.ThingOfGuid(_G.UnitGUID(unit))
        if kind and addLines(self, kind, id) and self.Show then self:Show() end
    end))
    pcall(tip.HookScript, tip, "OnTooltipSetItem", safely(function(self)
        local _, link = self:GetItem()
        if not link or secret(link) then return end
        local id = tonumber(string.match(link, "item:(%d+)"))
        if id and addLines(self, "i", id) and self.Show then self:Show() end
    end))
end

local function install()
    local processor, types = rawget(_G, "TooltipDataProcessor"), _G.Enum and _G.Enum.TooltipDataType
    if type(processor) == "table" and type(processor.AddTooltipPostCall) == "function" and type(types) == "table" then
        if types.Unit then processor.AddTooltipPostCall(types.Unit, safely(onUnit)) end
        if types.Object then processor.AddTooltipPostCall(types.Object, safely(onObject)) end
        if types.Item then processor.AddTooltipPostCall(types.Item, safely(onItem)) end
        return "data"
    end
    hookScripts()
    return "script"
end

M.OnUnit, M.OnObject, M.OnItem = onUnit, onObject, onItem
M.Mode = install()

Q.OnChange(function() dirty = true end)
