local _, NS = ...
-- Target strip of the current step, in three groups: the square at the left of the card (the creature or NPC the title
-- names), under the card's head the use items and the other targets of the same task (droppers with their chance, the
-- creatures of the quest's other objectives with their count), and last one line that opens the further targets: weak
-- droppers and what the next steps in the same zone need. A click on a target takes the unit into the target and gives
-- a wanted creature its raid mark; nothing is marked by hovering or by nameplates
-- (the owner's choice). The mark is the secure macro's own /tm line: addon code must not call SetRaidTarget in Forever
-- (blocked action). The strip and its secure buttons hang on UIParent, never on the step window: a frame with a
-- protected child anchored to it turns protected itself and the window could no longer change its height in combat.
-- The strip sits at a fixed offset from the window's top left (Strip.SetFrame, called by the window), so it never has
-- to move while the card around it changes. In combat nothing secure is touched; changes wait for
-- PLAYER_REGEN_ENABLED, and a square that no longer fits the step turns invisible until then. Texts (distances,
-- counts) are no secure attributes and refresh in combat too.
local Q, Tx, A = NS.Quest, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local tr = NS.Text
local L = {
    useItem = tr("Benutzen", "Use"),
}
local LB, V = NS.Labels, NS.View

local MAX_OWN, MAX_FURTHER = 5, 6                      -- targets of the task (with the square), further ones behind the line
local MAX_ITEMS, SCAN_STEPS = 4, 15                   -- targets of the next steps in the same zone, not only one quest
local MAX_DROPPERS = 3          -- creatures named at once for one collect objective, the others are further targets
local ITEM_SCAN_STEPS = 15      -- quests whose use item is offered: those of the next steps, not only the current one
local LEAD = 40                 -- the square in the card's head
local ROW_H, LINE_H = 24, 20    -- a target row, the line that opens the further targets
local MODEL, EDGE_PAD, INFO_W, DIST_W = 20, 2, 38, 48   -- portrait, inner space, the two numbers at the right
local SECTION_GAP, ITEM_SIZE, ITEM_GAP = 4, 28, 4
local DIM_BELOW = 0.15          -- a creature that drops the item this rarely is shown dimmed
-- first target star, then circle, diamond, triangle, moon
local MARKS = {1, 2, 3, 4, 5}

local Strip = {}
UI.ActionStrip = Strip

local window                    -- the step window, set by Attach
local strip                     -- the secure strip, built on the first apply with a window
local targetButtons, itemButtons = {}, {}
local leadButton                -- the square
local wanted = {own = {}, further = {}, byNpc = {}}
local items = {}                -- {id, icon}
local appliedHeight = 0
local frameSpec = {left = 12, top = 54, right = 12, rows = 56}   -- where the strip hangs, where its rows start
local placedAt = {}                -- left, top, width of the last placement
local pending = false
local events

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e, f = pcall(fn, ...)
    if ok then return a, b, c, d, e, f end
    return nil
end

local function inCombat() return call(InCombatLockdown) == true end

-- ---------------------------------------------------------------------------------------------
-- What the steps want
-- ---------------------------------------------------------------------------------------------

local function npcOf(target)
    if type(target) == "table" and target[1] == "n" and type(target[2]) == "number" then return target[2] end
end

-- Creatures that drop the item of an objective, the best yield first (task.yields: "n123" = chance per kill):
-- {{id, yield}}. All of them; the caller shows the first few.
local function droppersOf(task)
    local out = {}
    if type(task) ~= "table" or type(task.yields) ~= "table" then return out end
    for key, yield in pairs(task.yields) do
        local id = type(key) == "string" and tonumber(key:match("^n(%d+)$"))
        if id and type(yield) == "number" and yield > 0 then out[#out + 1] = {id = id, yield = yield} end
    end
    table.sort(out, function(a, b) if a.yield ~= b.yield then return a.yield > b.yield end return a.id < b.id end)
    return out
end

-- The targets of the current task (own) and further ones (further), unique by npc id. Own: the NPC or creature of the
-- current step first (entry.lead when the card names it, it becomes the square), the best droppers of a collect step,
-- the creatures of the other objectives of the same quest in the same zone. Further: the droppers that did not fit and
-- the creatures of the next steps in the zone. Nothing while the way starts with a flight or another continent.
local function collectTargets()
    local own, further, byNpc = {}, {}, {}
    local steps = Q.Steps()
    local first = steps[1]
    local function add(list, limit, npc, step, fields)
        if not npc or byNpc[npc] or #list >= limit then return nil end
        local entry = fields or {}
        entry.npc, entry.step, entry.name = npc, step, Tx.TargetName({"n", npc})
        if not entry.name then return nil end
        list[#list + 1] = entry
        byNpc[npc] = entry
        return entry
    end
    if not first or first.lead or first.kind == "R" then return {own = own, further = further, byNpc = byNpc} end
    local zone = first.site and first.site.zone
    if first.kind == "A" or first.kind == "T" then
        add(own, MAX_OWN, npcOf(first.site and first.site.who), first, {talk = true, lead = true})
    end
    local late = {}                                          -- droppers past the first three
    for i = 1, math.min(#steps, SCAN_STEPS) do
        local step = steps[i]
        local here = not (zone and step.site and step.site.zone and step.site.zone ~= zone)   -- the same zone only
        if (step.kind == "O" or step.kind == "G") and here then
            local mine = i == 1 or (step.quest ~= nil and step.quest == first.quest and first.kind == "O")
            local list, limit = mine and own or further, mine and MAX_OWN or MAX_FURTHER
            local target = step.task and step.task.target
            local npc = npcOf(target)
            if npc then
                add(list, limit, npc, step, {lead = i == 1, talk = V.Type(step) == "talk" or nil})
            elseif type(target) == "table" and target[1] == "i" then
                for n, d in ipairs(droppersOf(step.task)) do
                    if n <= MAX_DROPPERS then add(list, limit, d.id, step, {yield = d.yield})
                    elseif mine then late[#late + 1] = {d = d, step = step} end
                end
            end
        end
    end
    for _, l in ipairs(late) do add(further, MAX_FURTHER, l.d.id, l.step, {yield = l.d.yield}) end
    -- a creature keeps its mark while it stays in the list; new ones take the first free mark
    local used, all = {}, {}
    for _, list in ipairs({own, further}) do
        for _, entry in ipairs(list) do if not entry.talk then all[#all + 1] = entry end end
    end
    for _, entry in ipairs(all) do
        local old = wanted.byNpc[entry.npc]
        if old and old.mark and not used[old.mark] then entry.mark = old.mark; used[old.mark] = true end
    end
    for _, entry in ipairs(all) do
        if not entry.mark then
            for _, mark in ipairs(MARKS) do
                if not used[mark] then entry.mark = mark; used[mark] = true; break end
            end
        end
    end
    return {own = own, further = further, byNpc = byNpc}
end

-- Item ids named by the first steps ({"i", id} as target).
local function stepItems()
    local ids = {}
    local steps = Q.Steps()
    for i = 1, math.min(#steps, SCAN_STEPS) do
        local target = steps[i].task and steps[i].task.target
        if type(target) == "table" and target[1] == "i" and type(target[2]) == "number" then ids[target[2]] = true end
    end
    return ids
end

-- Quests of the first steps: {[qid] = true}.
local function stepQuests()
    local out = {}
    local steps = Q.Steps()
    for i = 1, math.min(#steps, ITEM_SCAN_STEPS) do
        local qid = steps[i].quest
        if qid and qid > 0 then out[qid] = true end
    end
    return out
end

-- Zone of the data set the character stands in, nil when unknown.
local function hereZone(data)
    local mapID = A.Position()
    return data and mapID and NS.Route and NS.Route.DataZone(data, mapID) or nil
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

-- The use item the game names for the quests in the log (the quest log's special item, the one Blizzard's tracker
-- shows a button for), only those of the first steps (rank 1) and those of the character's zone (rank 2):
-- {[itemID] = rank}.
local function logItems(fromSteps)
    local ids = {}
    local log = C_QuestLog
    local shown = log and call(log.GetNumQuestLogEntries)
    if (tonumber(shown) or 0) < 1 then return ids end
    local data = Q.Data and Q.Data()
    local zone = hereZone(data)
    for index = 1, tonumber(shown) or 0 do                  -- the log by index: no lookup function is needed
        local info = call(log.GetInfo, index)
        local qid = type(info) == "table" and not info.isHeader and info.questID
        local rank = qid and (fromSteps[qid] and 1 or (zone and inZone(data, qid, zone) and 2))
        if rank then
            local link = call(GetQuestLogSpecialItemInfo, index)
            local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
            if id and (ids[id] or 3) > rank then ids[id] = rank end
        end
    end
    return ids
end

-- Item ids in the bags, each once; questOf[id] = the quest the game names for the item (a quest item of a quest).
-- Item functions: the client may only have them in C_Item (the old globals are gone there), older ones only globally.
local function itemSpell(id)
    return call(C_Item and C_Item.GetItemSpell, id) or call(GetItemSpell, id)
end
local function itemInstant(id)
    local r = {call(C_Item and C_Item.GetItemInfoInstant, id)}
    if r[1] == nil then r = {call(GetItemInfoInstant, id)} end
    return unpack(r, 1, 7)
end

local function bagItemIds()
    local ids, seen, quest = {}, {}, {}
    local cont = C_Container
    local slotsOf = cont and cont.GetContainerNumSlots or GetContainerNumSlots
    local idOf = cont and cont.GetContainerItemID or GetContainerItemID
    local questOf = cont and cont.GetContainerItemQuestInfo
    for bag = 0, 4 do
        local slots = call(slotsOf, bag) or 0
        for slot = 1, slots do
            local id = call(idOf, bag, slot)
            if id and not seen[id] then
                seen[id] = true; ids[#ids + 1] = id
                local info = call(questOf, bag, slot)
                if type(info) == "table" and info.isQuestItem == true and tonumber(info.questID) then
                    quest[id] = tonumber(info.questID)
                end
            end
        end
    end
    return ids, quest
end

local function itemIcon(id)
    return call(GetItemIcon, id) or (C_Item and call(C_Item.GetItemIconByID, id)) or select(5, itemInstant(id))
end

-- The use item the quest log names for a quest, nil when there is none.
local function stepItemOf(qid)
    local log = C_QuestLog
    local shown = log and call(log.GetNumQuestLogEntries)
    for index = 1, tonumber(shown) or 0 do
        local info = call(log.GetInfo, index)
        if type(info) == "table" and not info.isHeader and info.questID == qid then
            local link = call(GetQuestLogSpecialItemInfo, index)
            return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        end
    end
    return nil
end

local function itemName(id)
    local name = call(C_Item and C_Item.GetItemNameByID, id)
    if type(name) == "string" and not A.Secret(name) and name ~= "" then return name end
    return Tx.TargetName({"i", id})
end

local function collectItems()
    local list = {}
    -- the path says "hearthstone" now or before the current step: the stone is the first button
    local first = Q.Steps()[1]
    if first and first.lead and first.lead.kind == "H" and A.HearthIn() then
        list[1] = {id = A.HEARTHSTONE, icon = itemIcon(A.HEARTHSTONE), name = itemName(A.HEARTHSTONE)}
    end
    for _, ev in ipairs(first and first.before or {}) do
        if ev.e == "hearth" and #list == 0 and A.HearthIn() then
            list[1] = {id = A.HEARTHSTONE, icon = itemIcon(A.HEARTHSTONE), name = itemName(A.HEARTHSTONE)}
        end
    end
    -- only items of quests that matter now: the quests of the next steps, then those of the zone; no other bag items
    local fromSteps = stepQuests()
    local named, fromLog = stepItems(), logItems(fromSteps)
    local ids, questOf = bagItemIds()
    -- 0 the current task, 1 the next steps, 2 the zone
    local current = first and first.quest and stepItemOf(first.quest)
    local function rank(id)
        if id == current or (first and first.quest and questOf[id] == first.quest) then return 0 end
        if fromLog[id] then return fromLog[id] end
        if named[id] or (questOf[id] and fromSteps[questOf[id]]) then return 1 end
        return nil
    end
    local ranked = {}
    for _, id in ipairs(ids) do
        if id ~= A.HEARTHSTONE and rank(id) and itemSpell(id) then ranked[#ranked + 1] = id end
    end
    table.sort(ranked, function(a, b)
        if rank(a) ~= rank(b) then return rank(a) < rank(b) end
        return a < b
    end)
    for _, id in ipairs(ranked) do
        if #list >= MAX_ITEMS then break end
        list[#list + 1] = {id = id, icon = itemIcon(id), name = itemName(id)}
    end
    return list
end

-- ---------------------------------------------------------------------------------------------
-- Raid marks
-- ---------------------------------------------------------------------------------------------

local function mayMark()
    if not call(IsInGroup) then return true end
    return call(UnitIsGroupLeader, "player") == true or call(UnitIsGroupAssistant, "player") == true
end

-- The macro of a target button: a corpse in the target is dropped, /targetexact takes the next unit of the name when
-- the target already has it, and a wanted creature gets its mark (only alive and hostile, only when the player may mark).
-- The raid mark a click on the entry sets, nil when it sets none (talk row, switch off, no right to mark in a group).
local function markOf(entry)
    local markOn = Q.db and Q.db.ui and Q.db.ui.markTargets ~= false
    if entry.mark and markOn and mayMark() then return entry.mark end
end

local function targetMacro(entry)
    local lines = {"/cleartarget [dead]", "/targetexact " .. entry.name}
    local mark = markOf(entry)
    if mark then lines[#lines + 1] = "/tm [@target,harm,nodead] " .. mark end
    return table.concat(lines, "\n")
end
Strip.TargetMacro = targetMacro

-- ---------------------------------------------------------------------------------------------
-- Distances (texts only: they may change in combat)
-- ---------------------------------------------------------------------------------------------

local function hasComp(site, key)
    if type(site) ~= "table" or type(site.comp) ~= "table" then return false end
    for _, c in ipairs(site.comp) do if c.key == key then return true end end
    return false
end

-- The player's place on the route's coordinate system: world, x, y, continent; nil when unknown.
local function playerPlace()
    local route = Q.route
    local world = route and route.world
    if not (world and type(world.PosOnMap) == "function") then return nil end
    local mapID, x, y = A.Position()
    if not (mapID and x) then return nil end
    local px, py, continent = world:PosOnMap(mapID, x, y)
    if not px then return nil end
    return world, px, py, continent
end

-- Yards to the nearest place of this creature (the sites of the objective whose creatures include it), nil when unknown
-- or on another continent.
local function entryYards(entry, world, px, py, continent)
    local step = entry.step
    local best
    local function consider(site)
        if type(site) ~= "table" or not site.x or not site.y then return end
        if world:Continent(site.zone) ~= continent then return end
        local dx, dy = site.x - px, site.y - py
        local d = math.sqrt(dx * dx + dy * dy)
        if not best or d < best then best = d end
    end
    if entry.talk then
        consider(step and step.site)
        return best
    end
    local key = "n" .. entry.npc
    local ids = step and step.task and step.task.sites
    if type(ids) == "table" and type(world.sites) == "table" then
        for _, sid in ipairs(ids) do
            local site = world.sites[sid]
            if hasComp(site, key) then consider(site) end
        end
    elseif step and hasComp(step.site, key) then
        consider(step.site)
    end
    return best
end

-- Distance texts of the shown target rows. Called about once a second by the step window, and after every layout. The
-- square has none: the card shows its distance.
function Strip.UpdateDistances()
    if not (strip and strip:IsShown()) then return end
    local world, px, py, continent = playerPlace()
    for _, b in ipairs(targetButtons) do
        if b:IsShown() and b.entry then
            local d = world and entryYards(b.entry, world, px, py, continent)
            b.dist:SetText(d and string.format(LB.yards, math.floor(d + 0.5)) or "")
        end
    end
end

-- Chance or count at the right of a row: the drop chance, else how far the objective of the creature is.
local function updateInfo(b)
    local entry = b.entry
    local text = ""
    if entry.yield then text = string.format(LB.chance, math.floor(entry.yield * 100 + 0.5))
    elseif not entry.talk then text = V.Count(entry.step) or "" end
    b.info:SetText(text)
end

-- Icon of the item the quest log names for a quest (the quest's use item), nil when there is none.
function Strip.QuestItemIcon(qid)
    local id = qid and stepItemOf(qid)
    return id and itemIcon(id) or nil
end

-- ---------------------------------------------------------------------------------------------
-- Buttons
-- ---------------------------------------------------------------------------------------------

local function showTooltip(button)
    if not (GameTooltip and GameTooltip.SetOwner) then return end
    GameTooltip:SetOwner(button, "ANCHOR_BOTTOM")
    if button.itemId then
        if GameTooltip.SetItemByID then GameTooltip:SetItemByID(button.itemId) else GameTooltip:SetText(L.useItem) end
    else
        GameTooltip:SetText(button.targetName or "")
        if button.step and GameTooltip.AddLine then GameTooltip:AddLine(Tx.StepTitle(button.step), Th.PaletteColor("textSoft")) end
    end
    GameTooltip:Show()
end

-- A one pixel frame: the edge texture fills the parent, the fill sits one pixel inside.
local function boxed(parent, edgeKey, fillKey, layer)
    local edge = parent:CreateTexture(nil, layer)
    local fill = parent:CreateTexture(nil, layer)
    Th.Tint(edge, "SetColorTexture", edgeKey)
    Th.Tint(fill, "SetColorTexture", fillKey)
    return edge, fill
end

local function inset(fill, parent, pad)
    fill:ClearAllPoints()
    fill:SetPoint("TOPLEFT", parent, "TOPLEFT", pad, -pad); fill:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -pad, pad)
end

local function hoverScripts(b)
    b:SetScript("OnEnter", function(self) self.hover:Show(); showTooltip(self) end)
    b:SetScript("OnLeave", function(self)
        self.hover:Hide()
        if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end
    end)
end

-- Portrait of a creature: the model when the client can show it, else the symbol of the step.
local function setPortrait(b, entry)
    if b.portraitOf == entry.npc then return end               -- the model is not loaded anew on every update
    b.portraitOf = entry.npc
    local shown = false
    if not b.model and CreateFrame then
        local ok, model = pcall(CreateFrame, "PlayerModel", nil, b)
        if ok and model then
            if b == leadButton then
                model:SetPoint("TOPLEFT", b, "TOPLEFT", 1, -1); model:SetSize(LEAD - 2, LEAD - 2)
            else
                model:SetSize(MODEL, MODEL); model:SetPoint("LEFT", b, "LEFT", EDGE_PAD, 0)
            end
            if model.EnableMouse then model:EnableMouse(false) end
            b.model = model
        end
    end
    if b.model and b.model.SetCreature and pcall(b.model.SetCreature, b.model, entry.npc) then
        b.model:Show(); b.icon:Hide(); shown = true
    elseif b.model then
        b.model:Hide()
    end
    if not shown then
        V.SetGlyph(b.icon, V.Type(entry.step), "gold")
        b.icon:Show()
    end
end

local function secureButton()
    local b = CreateFrame("Button", nil, strip, "SecureActionButtonTemplate")
    -- both: the secure template acts on up or down depending on the ActionButtonUseKeyDown setting
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:HookScript("OnHide", function(self) self.portraitOf = nil end)     -- the client may drop a hidden model: load it anew
    return b
end

-- The square of the card: the creature or NPC the title names.
local function newLead()
    local b = secureButton()
    b:SetSize(LEAD, LEAD)
    b.edge, b.fill = boxed(b, "edge", "inset", "BACKGROUND")
    b.edge:SetAllPoints(); inset(b.fill, b, 1)
    b.icon = b:CreateTexture(nil, "ARTWORK"); b.icon:SetSize(22, 22); b.icon:SetPoint("CENTER", b, "CENTER", 0, 0)
    b.hover = b:CreateTexture(nil, "OVERLAY"); b.hover:SetAllPoints()
    Th.Tint(b.hover, "SetColorTexture", "hover", .12); b.hover:Hide()
    b:SetScript("OnEnter", function(self) self.hover:Show(); Th.Tint(self.edge, "SetColorTexture", "gold"); showTooltip(self) end)
    b:SetScript("OnLeave", function(self)
        self.hover:Hide(); Th.Tint(self.edge, "SetColorTexture", "edge")
        if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end
    end)
    return b
end

-- One target row: portrait, name, drop chance or count, distance.
local function newTarget()
    local b = secureButton()
    b:SetHeight(ROW_H)
    b.fill = b:CreateTexture(nil, "BACKGROUND"); b.fill:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    b.fill:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 2)                  -- two pixels of air between the rows
    Th.Tint(b.fill, "SetColorTexture", "panelRaised", .7)
    b.hover = b:CreateTexture(nil, "BORDER"); b.hover:SetAllPoints(b.fill)
    Th.Tint(b.hover, "SetColorTexture", "hover", .09); b.hover:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK"); b.icon:SetSize(MODEL - 6, MODEL - 6)
    b.icon:SetPoint("LEFT", b, "LEFT", EDGE_PAD + 3, 1)
    b.dist = K.Text(b, "", "caption", "dim")
    b.dist:SetSize(DIST_W, 14); b.dist:SetJustifyH("RIGHT"); b.dist:SetWordWrap(false)
    b.dist:SetPoint("RIGHT", b, "RIGHT", -6, 1)
    b.info = K.Text(b, "", "caption", "text")
    b.info:SetSize(INFO_W, 14); b.info:SetJustifyH("RIGHT"); b.info:SetWordWrap(false)
    b.info:SetPoint("RIGHT", b.dist, "LEFT", -2, 0)
    b.name = K.Text(b, "", "body", "text")
    b.name:SetHeight(16); b.name:SetJustifyH("LEFT"); b.name:SetWordWrap(false)
    b.name:SetPoint("LEFT", b, "LEFT", 26, 1)
    hoverScripts(b)
    return b
end

-- A usable item: icon with count and cooldown; a single one is a row with its name, several are squares.
local function newItem()
    local b = secureButton()
    b:SetSize(ITEM_SIZE, ITEM_SIZE)
    b.fill = b:CreateTexture(nil, "BACKGROUND"); b.fill:SetAllPoints()
    Th.Tint(b.fill, "SetColorTexture", "panelRaised", .7)
    b.edge = b:CreateTexture(nil, "BORDER"); b.edge:SetPoint("LEFT", b, "LEFT", 0, 0); b.edge:SetSize(ITEM_SIZE, ITEM_SIZE)
    Th.Tint(b.edge, "SetColorTexture", "goldDim")
    b.icon = b:CreateTexture(nil, "ARTWORK"); inset(b.icon, b.edge, 1)
    b.hover = b:CreateTexture(nil, "OVERLAY"); b.hover:SetAllPoints()
    Th.Tint(b.hover, "SetColorTexture", "hover", .12); b.hover:Hide()
    b.count = K.Text(b, "", "caption", "text")
    b.count:SetPoint("BOTTOMRIGHT", b.icon, "BOTTOMRIGHT", -1, 1)
    b.name = K.Text(b, "", "body", "text")
    b.name:SetHeight(16); b.name:SetJustifyH("LEFT"); b.name:SetWordWrap(false)
    b.name:SetPoint("LEFT", b, "LEFT", ITEM_SIZE + 8, 0); b.name:SetPoint("RIGHT", b, "RIGHT", -6, 0)
    local cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
    cd:SetAllPoints(b.icon)
    b.cooldown = cd
    hoverScripts(b)
    return b
end

local function itemCooldown(id)
    local cont = C_Container
    local start, duration = call(cont and cont.GetItemCooldown, id)
    if A.Secret(start) or A.Secret(duration) then return start, duration end
    if start == nil then start, duration = call(GetItemCooldown, id) end
    return start, duration
end

local function updateItemButton(b)
    local id = b.itemId
    if not id then return end
    local count = call(C_Item and C_Item.GetItemCount, id) or call(GetItemCount, id)
    if A.Secret(count) then count = nil end
    b.count:SetText(count and count > 1 and tostring(count) or "")
    if b.cooldown and b.cooldown.SetCooldown then
        local start, duration = itemCooldown(id)
        if A.Secret(start) or A.Secret(duration) then return end           -- withheld in combat: the swipe stays as it is
        if start and duration and duration > 0 then b.cooldown:SetCooldown(start, duration)
        elseif b.cooldown.Clear then b.cooldown:Clear() end
    end
end

-- Width of the strip's rows: the window without its margins.
local function rowWidth()
    local wide = window and call(window.GetWidth, window)
    return (type(wide) == "number" and wide or 340) - frameSpec.left - frameSpec.right
end

-- Fills a target button from its entry (the secure attributes: out of combat only, apply() makes sure of it). The click
-- still sets the raid mark (macro); the button shows the creature, not the symbol.
local function fillTarget(b, entry)
    b.itemId, b.step, b.targetName, b.entry = nil, entry.step, entry.name, entry
    b:SetAttribute("type", "macro")
    b:SetAttribute("macrotext", targetMacro(entry))
    setPortrait(b, entry)
    if b == leadButton then return end
    updateInfo(b)
    b.name:SetWidth(math.max(40, rowWidth() - 26 - INFO_W - DIST_W - 14)); b.name:SetText(entry.name)
    b.dimmed = entry.yield ~= nil and entry.yield < DIM_BELOW
    Th.Tint(b.name, "SetTextColor", b.dimmed and "dim" or "text")
    Th.Tint(b.info, "SetTextColor", b.dimmed and "dim" or "text")
    b.dist:SetText("")
end

-- Places the strip inside the card with an absolute UIParent anchor: a fixed offset from the window's top left, and as
-- wide as the card's content. Out of combat only (the strip is protected through its secure buttons).
function Strip.Place()
    if not (strip and window) then return end
    if inCombat() then pending = true; return end
    local left, top = call(window.GetLeft, window), call(window.GetTop, window)
    local scale = (call(window.GetEffectiveScale, window) or 1) / (call(UIParent.GetEffectiveScale, UIParent) or 1)
    local wide = call(window.GetWidth, window)
    local width = type(wide) == "number" and math.max(60, (wide - frameSpec.left - frameSpec.right) * scale) or nil
    if left and top and placedAt.left == left and placedAt.top == top and placedAt.width == width and placedAt.scale == scale
        and placedAt.offset == frameSpec.top then return end
    placedAt.offset = frameSpec.top
    placedAt.left, placedAt.top, placedAt.width, placedAt.scale = left, top, width, scale
    strip:ClearAllPoints()
    if left and top then
        strip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (left + frameSpec.left) * scale,
            (top - frameSpec.top) * scale)
    else
        strip:SetPoint("CENTER", UIParent, "CENTER", 360, -40)
    end
    if width then strip:SetWidth(width) end
    strip:SetFrameStrata(call(window.GetFrameStrata, window) or "MEDIUM")
    strip:SetFrameLevel((call(window.GetFrameLevel, window) or 1) + 5)
end

-- The step window keeps room for the strip inside its card: it lays out anew whenever the strip height changes (the
-- strip fills after the window drew, e.g. on bag updates or after combat).
local function setHeight(h)
    if h == appliedHeight then return end
    appliedHeight = h
    if UI.RefreshStepBar then pcall(UI.RefreshStepBar) end
end

-- Whether the further targets are open: the player's choice, else open in the detailed display only.
local function isOpen()
    local c = Q.db and Q.db.ui and Q.db.ui.stepWindow
    if type(c) ~= "table" then return false end
    if c.targetsOpen ~= nil then return c.targetsOpen == true end
    return c.density == "detailed"
end

local function hideAll()
    if leadButton then leadButton:Hide() end
    for _, b in ipairs(targetButtons) do b:Hide() end
    for _, b in ipairs(itemButtons) do b:Hide() end
    strip.line:Hide()
    strip:Hide(); setHeight(0)
end

-- What is visible without touching anything secure: the whole strip goes with the window, and the square goes when the
-- step under it has changed. Alpha only, so it works in combat.
local function updateVisibility()
    if not strip then return end
    strip:SetAlpha(window and window:IsShown() and 1 or 0)
    if leadButton then
        local entry = wanted.own[1]
        leadButton:SetAlpha(entry and entry.lead and leadButton.entry and leadButton.entry.npc == entry.npc and 1 or 0)
    end
end

local function apply()
    if not (strip and window) then return end
    updateVisibility()
    if inCombat() then pending = true; return end
    pending = false
    local showTargets = Q.status == "ready" and Q.db and Q.db.ui and Q.db.ui.targetsShown ~= false
    local own, more = showTargets and wanted.own or {}, showTargets and wanted.further or {}
    local list = Q.status == "ready" and items or {}
    local windowShown = window.IsShown and window:IsShown()
    if (#own == 0 and #more == 0 and #list == 0) or not windowShown then hideAll(); return end

    -- the square in the card's head
    local first = own[1] and own[1].lead and own[1] or nil
    if first then
        if not leadButton then leadButton = newLead(); leadButton:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0) end
        fillTarget(leadButton, first)
        leadButton:Show()
    elseif leadButton then
        leadButton.entry = nil
        leadButton:Hide()
    end
    -- under the head: use items, the other targets of the task, the line for the further ones
    local y = frameSpec.rows
    local top = y
    for i, it in ipairs(list) do
        local b = itemButtons[i] or newItem(); itemButtons[i] = b
        b.itemId, b.step, b.targetName, b.entry = it.id, nil, nil, nil
        b:SetAttribute("type", "item")
        b:SetAttribute("item", "item:" .. it.id)
        if it.icon then b.icon:SetTexture(it.icon); b.icon:SetVertexColor(1, 1, 1) end
        updateItemButton(b)
        b:ClearAllPoints(); b:SetPoint("TOPLEFT", strip, "TOPLEFT", (i - 1) * (ITEM_SIZE + ITEM_GAP), -y)
        local wide = #list == 1 and it.name ~= nil
        if wide then b:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, -y) else b:SetWidth(ITEM_SIZE) end
        b.name:SetText(wide and it.name or ""); b.name:SetShown(wide)
        b:Show()
    end
    if #list > 0 then y = y + ITEM_SIZE + SECTION_GAP end
    for i = #list + 1, #itemButtons do itemButtons[i]:Hide() end
    local used = 0
    local function row(entry)
        used = used + 1
        local b = targetButtons[used] or newTarget(); targetButtons[used] = b
        fillTarget(b, entry)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, -y); b:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, -y)
        b:Show()
        y = y + ROW_H
    end
    for i = first and 2 or 1, #own do row(own[i]) end
    local open = isOpen()
    if #more > 0 then
        local names = {}
        for i, entry in ipairs(more) do names[i] = entry.name end
        strip.line.label:SetText(LB.otherTargets .. " (" .. #more .. ")")
        local wide = strip.line.label:GetStringWidth() or 0
        strip.line.label:SetWidth(math.ceil(wide > 0 and wide or 110) + 2)
        strip.line.names:SetText(open and "" or table.concat(names, ", "))
        Th.SetIcon(strip.line.chevron, open and "chevronDown" or "chevronRight", "dim")
        strip.line:ClearAllPoints()
        strip.line:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, -y); strip.line:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, -y)
        strip.line:Show()
        y = y + LINE_H
        for i = 1, open and #more or 0 do row(more[i]) end
    else
        strip.line:Hide()
    end
    for i = used + 1, #targetButtons do targetButtons[i]:Hide() end
    strip:SetHeight(math.max(LEAD, y))
    placedAt.left = nil                                      -- the size changed: place again
    Strip.Place()
    strip.line.names:SetWidth(math.max(1, rowWidth() - 26 - (strip.line.label:GetWidth() or 0) - 14))
    strip:Show()
    updateVisibility()
    Strip.UpdateDistances()
    setHeight(y - top)
end

local function build()
    strip = CreateFrame("Frame", "ZenialQuestActionStrip", UIParent)
    strip:SetSize(60, 10)
    strip:Hide()
    -- the line that opens the further targets (no secure button)
    local line = CreateFrame("Button", nil, strip)
    strip.line = line
    line:SetHeight(LINE_H)
    line.chevron = K.Icon(line, "chevronRight", 12, "dim"); line.chevron:SetPoint("LEFT", line, "LEFT", 6, 0)
    line.label = K.Text(line, "", "caption", "textSoft")
    line.label:SetPoint("LEFT", line, "LEFT", 26, 0); line.label:SetHeight(14); line.label:SetWordWrap(false)
    line.names = K.Text(line, "", "caption", "dim")
    line.names:SetPoint("LEFT", line.label, "RIGHT", 8, 0)
    line.names:SetHeight(14); line.names:SetJustifyH("LEFT"); line.names:SetWordWrap(false)
    line:SetScript("OnClick", function() Strip.SetExpanded(not isOpen()) end)
    line:SetScript("OnEnter", function(self)
        Th.Tint(self.label, "SetTextColor", "text")
        if not (GameTooltip and GameTooltip.SetOwner) then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        for _, entry in ipairs(wanted.further) do GameTooltip:AddLine(entry.name, Th.PaletteColor("text")) end
        if inCombat() then GameTooltip:AddLine(LB.afterCombat, Th.PaletteColor("warning")) end
        GameTooltip:Show()
    end)
    line:SetScript("OnLeave", function(self)
        Th.Tint(self.label, "SetTextColor", "textSoft")
        if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end
    end)
    line:Hide()
    if window.HookScript then
        window:HookScript("OnShow", function() apply() end)
        window:HookScript("OnHide", function() apply() end)
    end
end

-- ---------------------------------------------------------------------------------------------
-- Public
-- ---------------------------------------------------------------------------------------------

function Strip.Attach(parent)
    if not parent then return end
    window = parent
    if not strip then build() end
    Strip.Refresh()
end

-- Height of what stands under the card's head (items, rows, the line); the square is not part of it.
function Strip.Height() return appliedHeight end

-- Whether the square shows the creature of the current step now.
function Strip.HasLead() return leadButton ~= nil and leadButton:IsShown() and leadButton:GetAlpha() > 0 and strip:IsShown() end

-- Whether a shown row stands for the objective of this quest (its count is on the row then).
function Strip.Covers(qid, obj)
    if not (strip and strip:IsShown()) then return false end
    for _, b in ipairs(targetButtons) do
        local step = b:IsShown() and b.entry and not b.entry.yield and b.entry.step
        if step and step.quest == qid and step.obj == obj then return true end
    end
    return false
end

-- Where the strip hangs: offsets from the window's edges, and where its rows start under its own top. Out of combat
-- only; the window keeps its card head as it is while fighting.
function Strip.SetFrame(left, top, right, rows)
    if frameSpec.left == left and frameSpec.top == top and frameSpec.right == right and frameSpec.rows == rows then return end
    if inCombat() then return end
    frameSpec.left, frameSpec.top, frameSpec.right, frameSpec.rows = left, top, right, rows
    apply()
end

function Strip.SetExpanded(open)
    local ui = Q.db.ui
    if type(ui.stepWindow) ~= "table" then ui.stepWindow = {} end
    ui.stepWindow.targetsOpen = open and true or false
    apply()
end

function Strip.Refresh()
    if Q.status == "ready" and Q.Current() then
        wanted = collectTargets()
        items = collectItems()
    else
        wanted = {own = {}, further = {}, byNpc = {}}
        items = {}
    end
    apply()
    for _, b in ipairs(targetButtons) do                     -- counts are texts: also in combat
        if b:IsShown() and b.entry then
            local now = wanted.byNpc[b.entry.npc]
            if now and now.step.key == b.entry.step.key then b.entry.step = now.step end
            updateInfo(b)
        end
    end
end

local function onEvent(_, event)
    if not Q.db then return end
    if event == "GROUP_ROSTER_UPDATE" or event == "PARTY_LEADER_CHANGED" then apply()        -- mark line on or off
    elseif event == "PLAYER_REGEN_ENABLED" then
        if pending then
            if Q.status == "ready" and Q.Current() then items = collectItems() end
            apply()
        end
    elseif event == "BAG_UPDATE_DELAYED" then
        if Q.status == "ready" and Q.Current() then items = collectItems() end
        apply()
    elseif event == "BAG_UPDATE_COOLDOWN" then
        for _, b in ipairs(itemButtons) do if b:IsShown() then updateItemButton(b) end end
    end
end

events = CreateFrame("Frame")
for _, name in ipairs({"GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED",
    "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED", "BAG_UPDATE_COOLDOWN"}) do
    pcall(events.RegisterEvent, events, name)
end
events:SetScript("OnEvent", onEvent)
