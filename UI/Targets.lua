local _, NS = ...
-- Target strip inside the card of the current step: one row per creature / NPC the next steps need (raid symbol, name,
-- drop chance, distance to the nearest place) and a row of squares for the use items of the quests of the next steps
-- and of the quests in the log that belong to the character's zone. A click on a
-- target row targets the unit and gives a wanted creature its raid mark; nothing is marked by hovering or by nameplates
-- (the owner's choice). The mark is the secure macro's own /tm line: addon code must not call SetRaidTarget in Forever
-- (blocked action). The strip and its secure buttons hang on UIParent, never on the step window: a frame with a
-- protected child anchored to it turns protected itself and the window could no longer change its height in combat.
-- The strip sits at a fixed offset from the window's top left (Strip.headerOffset, Strip.leftOffset, Strip.rightOffset,
-- set by the window), so it never has to move while the card around it changes. In combat nothing secure is touched;
-- changes wait for PLAYER_REGEN_ENABLED. The texts (distances) are no secure attributes and refresh in combat too.
local Q, Tx, A = NS.Quest, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local tr = NS.Text
local L = {
    talk = tr("Ansprechen", "Talk to"),
    useItem = tr("Benutzen", "Use"),
}
local LB = NS.Labels

local MAX_TARGETS, MAX_ITEMS, SCAN_STEPS = 5, 3, 15   -- targets of the next steps in the same zone, not only one quest
local MAX_DROPPERS = 3          -- creatures named for one collect objective
local ITEM_SCAN_STEPS = 15      -- quests whose use item is offered: those of the next steps, not only the current one
local ROW_H, ROW_GAP, MORE_H = 24, 2, 14     -- target rows one under the other, the "+2" line under them
local MODEL, EDGE_PAD, CHANCE_W, DIST_W = 22, 2, 36, 46   -- portrait, inner space, the two numbers at the right
local SECTION_GAP, ITEM_SIZE, ITEM_GAP = 4, 30, 4
local DIM_BELOW = 0.15          -- a creature that drops the item this rarely is shown dimmed
-- first target star, then circle, diamond, triangle, moon
local MARKS = {1, 2, 3, 4, 5}

local Strip = {}
UI.ActionStrip = Strip

local window                    -- the step window, set by Attach
local strip                     -- the secure strip, built on the first apply with a window
local targetButtons, itemButtons = {}, {}
local wanted = {list = {}, byNpc = {}, more = {}}
local items = {}                -- {id, icon}
local appliedHeight = 0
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

-- Up to three creatures / NPCs from the first steps, unique by npc id: the creature of a kill objective, the creatures
-- that drop the item of a collect objective (with their chance); the first step may also name an NPC to talk to.
-- The third value lists the droppers that did not fit.
local function collectTargets()
    local list, byNpc, more = {}, {}, {}
    local steps = Q.Steps()
    local function add(npc, talk, step, yield)
        if not npc or byNpc[npc] or #list >= MAX_TARGETS then return end
        local entry = {npc = npc, talk = talk, step = step, yield = yield}
        list[#list + 1] = entry
        byNpc[npc] = entry
        entry.name = Tx.TargetName({"n", npc})
    end
    local zone = steps[1] and steps[1].site and steps[1].site.zone
    for i = 1, math.min(#steps, SCAN_STEPS) do
        if #list >= MAX_TARGETS then break end
        local step = steps[i]
        local here = not (zone and step.site and step.site.zone and step.site.zone ~= zone)   -- the same zone only
        if (step.kind == "O" or step.kind == "G") and here then
            local target = step.task and step.task.target
            local npc = npcOf(target)
            if npc then
                add(npc, nil, step)
            elseif type(target) == "table" and target[1] == "i" then
                local drops = droppersOf(step.task)
                for n, d in ipairs(drops) do
                    if n <= MAX_DROPPERS then add(d.id, nil, step, d.yield)
                    elseif not byNpc[d.id] then more[#more + 1] = d.id end
                end
            end
        elseif (step.kind == "A" or step.kind == "T") and i == 1 then
            add(npcOf(step.site and step.site.who), true, step)
        end
    end
    -- a creature keeps its mark while it stays in the list; new ones take the first free mark
    local used = {}
    for _, entry in ipairs(list) do
        local old = not entry.talk and wanted.byNpc[entry.npc]
        if old and old.mark and not used[old.mark] then entry.mark = old.mark; used[old.mark] = true end
    end
    for _, entry in ipairs(list) do
        if not entry.talk and not entry.mark then
            for _, mark in ipairs(MARKS) do
                if not used[mark] then entry.mark = mark; used[mark] = true; break end
            end
        end
    end
    for i = #more, 1, -1 do if byNpc[more[i]] then table.remove(more, i) end end
    return list, byNpc, more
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

local function collectItems()
    local list = {}
    -- the path says "hearthstone" before the current step: the stone is the first button
    local first = Q.Steps()[1]
    for _, ev in ipairs(first and first.before or {}) do
        if ev.e == "hearth" and A.HearthIn() then list[1] = {id = A.HEARTHSTONE, icon = itemIcon(A.HEARTHSTONE)}; break end
    end
    -- only items of quests that matter now: the quests of the next steps, then those of the zone; no other bag items
    local fromSteps = stepQuests()
    local named, fromLog = stepItems(), logItems(fromSteps)
    local ids, questOf = bagItemIds()
    local function rank(id)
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
        list[#list + 1] = {id = id, icon = itemIcon(id)}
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

-- Distance texts of the shown target rows. Called about once a second by the step window, and after every layout.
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

-- Icon of the item the quest log names for a quest (the quest's use item), nil when there is none.
function Strip.QuestItemIcon(qid)
    if not qid then return nil end
    local log = C_QuestLog
    local shown = log and call(log.GetNumQuestLogEntries)
    for index = 1, tonumber(shown) or 0 do
        local info = call(log.GetInfo, index)
        if type(info) == "table" and not info.isHeader and info.questID == qid then
            local link = call(GetQuestLogSpecialItemInfo, index)
            local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
            return id and itemIcon(id) or nil
        end
    end
    return nil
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
        if button.step and GameTooltip.AddLine then GameTooltip:AddLine(Tx.StepTitle(button.step), .8, .8, .8) end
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

-- Portrait of a creature: the model when the client can show it, else a theme icon.
local function setPortrait(b, entry)
    if b.portraitOf == entry.npc then return end               -- the model is not loaded anew on every update
    b.portraitOf = entry.npc
    local shown = false
    if not b.model and CreateFrame then
        local ok, model = pcall(CreateFrame, "PlayerModel", nil, b)
        if ok and model then
            model:SetSize(MODEL, MODEL); model:SetPoint("LEFT", b, "LEFT", EDGE_PAD, 0)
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
        Th.SetIcon(b.icon, entry.talk and "quests" or "pvp", "gold")
        b.icon:Show()
    end
end

-- One target row: portrait, name, drop chance, distance.
local function newTarget()
    local b = CreateFrame("Button", nil, strip, "SecureActionButtonTemplate")
    -- both: the secure template acts on up or down depending on the ActionButtonUseKeyDown setting
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetHeight(ROW_H)
    b.edge, b.fill = boxed(b, "line", "row", "BACKGROUND")
    b.edge:SetAllPoints(); inset(b.fill, b, 1)
    b.hover = b:CreateTexture(nil, "BORDER"); b.hover:SetAllPoints()
    Th.Tint(b.hover, "SetColorTexture", "hover", .09); b.hover:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK"); b.icon:SetSize(MODEL - 6, MODEL - 6)
    b.icon:SetPoint("LEFT", b, "LEFT", EDGE_PAD + 3, 0)
    b.dist = K.Text(b, "", "caption", "dim")
    b.dist:SetSize(DIST_W, 14); b.dist:SetJustifyH("RIGHT"); b.dist:SetWordWrap(false)
    b.dist:SetPoint("RIGHT", b, "RIGHT", -6, 0)
    b:HookScript("OnHide", function(self) self.portraitOf = nil end)     -- the client may drop a hidden model: load it anew
    b.chance = K.Text(b, "", "caption", "textSoft")
    b.chance:SetSize(CHANCE_W, 14); b.chance:SetJustifyH("RIGHT"); b.chance:SetWordWrap(false)
    b.chance:SetPoint("RIGHT", b.dist, "LEFT", -4, 0)
    b.name = K.Text(b, "", "body", "text")
    b.name:SetHeight(14); b.name:SetJustifyH("LEFT"); b.name:SetWordWrap(false)
    b.name:SetPoint("LEFT", b, "LEFT", EDGE_PAD + MODEL + 6, 0)
    hoverScripts(b)
    return b
end

-- One square for a usable item: icon, count, cooldown.
local function newItem()
    local b = CreateFrame("Button", nil, strip, "SecureActionButtonTemplate")
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetSize(ITEM_SIZE, ITEM_SIZE)
    b.edge = b:CreateTexture(nil, "BACKGROUND"); b.edge:SetAllPoints()
    Th.Tint(b.edge, "SetColorTexture", "btnEdge")
    b.hover = b:CreateTexture(nil, "BORDER"); b.hover:SetAllPoints()
    Th.Tint(b.hover, "SetColorTexture", "hover", .09); b.hover:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK"); inset(b.icon, b, 1)
    b.count = K.Text(b, "", "caption", "text")
    b.count:SetPoint("BOTTOMRIGHT", b.icon, "BOTTOMRIGHT", -1, 1)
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

-- Fills a target tile from its entry (the secure attributes: out of combat only, apply() makes sure of it). The click
-- still sets the raid mark (macro); the tile shows the creature, not the symbol.
local function fillTarget(b, entry)
    b.itemId, b.step, b.targetName, b.entry = nil, entry.step, entry.name, entry
    b:SetAttribute("type", "macro")
    b:SetAttribute("macrotext", targetMacro(entry))
    setPortrait(b, entry)
    local chance = entry.yield and math.floor(entry.yield * 100 + 0.5)
    b.chance:SetText(chance and string.format(LB.chance, chance) or "")
    b.chance:SetShown(chance ~= nil)
    b.name:SetPoint("RIGHT", chance and b.chance or b.dist, "LEFT", -4, 0)
    b.name:SetText(entry.name)
    b.dimmed = entry.yield ~= nil and entry.yield < DIM_BELOW
    Th.Tint(b.name, "SetTextColor", b.dimmed and "dim" or "text")
    Th.Tint(b.chance, "SetTextColor", b.dimmed and "dim" or "textSoft")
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
    local width = type(wide) == "number" and math.max(60, (wide - (Strip.leftOffset or 0) - (Strip.rightOffset or 0)) * scale) or nil
    if left and top and placedAt.left == left and placedAt.top == top and placedAt.width == width and placedAt.scale == scale then return end
    placedAt.left, placedAt.top, placedAt.width, placedAt.scale = left, top, width, scale
    strip:ClearAllPoints()
    if left and top then
        strip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * scale + (Strip.leftOffset or 0) * scale,
            top * scale - (Strip.headerOffset or 26) * scale)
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

local function hideAll()
    for _, b in ipairs(targetButtons) do b:Hide() end
    for _, b in ipairs(itemButtons) do b:Hide() end
    strip.more:Hide()
    strip:Hide(); setHeight(0)
end

local function apply()
    if not (strip and window) then return end
    if inCombat() then pending = true; return end
    pending = false
    local targets, list = {}, {}
    local showTargets = Q.status == "ready" and Q.db and Q.db.ui and Q.db.ui.targetsShown ~= false
    local showItems = Q.status == "ready"
    if showTargets then
        for _, entry in ipairs(wanted.list) do if entry.name then targets[#targets + 1] = entry end end
    end
    if showItems then list = items end
    local windowShown = window.IsShown and window:IsShown()
    if (#targets == 0 and #list == 0) or not windowShown then hideAll(); return end

    -- the target rows one under the other, "+2" under them when droppers did not fit, then a line of item squares
    local y = 0
    for i, entry in ipairs(targets) do
        local b = targetButtons[i] or newTarget(); targetButtons[i] = b
        fillTarget(b, entry)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, -y); b:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, -y)
        b:Show()
        y = y + ROW_H + (i < #targets and ROW_GAP or 0)
    end
    for i = #targets + 1, #targetButtons do targetButtons[i]:Hide() end
    local more = showTargets and wanted.more or {}
    if #targets > 0 and #more > 0 then
        strip.more.text:SetText(string.format(LB.moreTargets, #more))
        strip.more:ClearAllPoints(); strip.more:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, -(y + 1))
        strip.more:Show()
        y = y + 1 + MORE_H
    else
        strip.more:Hide()
    end
    if #list > 0 then
        if y > 0 then y = y + SECTION_GAP end
        for i, it in ipairs(list) do
            local b = itemButtons[i] or newItem(); itemButtons[i] = b
            b.itemId, b.step, b.targetName, b.entry = it.id, nil, nil, nil
            b:SetAttribute("type", "item")
            b:SetAttribute("item", "item:" .. it.id)
            if it.icon then b.icon:SetTexture(it.icon); b.icon:SetVertexColor(1, 1, 1) end
            updateItemButton(b)
            b:ClearAllPoints(); b:SetPoint("TOPLEFT", strip, "TOPLEFT", (i - 1) * (ITEM_SIZE + ITEM_GAP), -y)
            b:Show()
        end
        y = y + ITEM_SIZE
    end
    for i = #list + 1, #itemButtons do itemButtons[i]:Hide() end
    strip:SetHeight(y)
    placedAt.left = nil                                      -- the size changed: place again
    Strip.Place()
    strip:Show()
    Strip.UpdateDistances()
    setHeight(y)
end

local function build()
    strip = CreateFrame("Frame", "ZenialQuestActionStrip", UIParent)
    strip:SetSize(60, 10)
    strip:Hide()
    -- "+2 more": the names in the tooltip (a plain frame, no secure part)
    strip.more = CreateFrame("Frame", nil, strip)
    strip.more:SetSize(120, MORE_H)
    strip.more:EnableMouse(true)
    strip.more.text = K.Text(strip.more, "", "caption", "dim")
    strip.more.text:SetAllPoints(); strip.more.text:SetJustifyH("LEFT"); strip.more.text:SetWordWrap(false)
    strip.more:SetScript("OnEnter", function(self)
        if not (GameTooltip and GameTooltip.SetOwner) then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        for _, id in ipairs(wanted.more) do GameTooltip:AddLine(Tx.TargetName({"n", id}) or ("#" .. id), 1, 1, 1) end
        GameTooltip:Show()
    end)
    strip.more:SetScript("OnLeave", function() if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end end)
    strip.more:Hide()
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

function Strip.Height() return appliedHeight end

function Strip.Refresh()
    if Q.status == "ready" and Q.Current() then
        wanted.list, wanted.byNpc, wanted.more = collectTargets()
        items = collectItems()
    else
        wanted.list, wanted.byNpc, wanted.more = {}, {}, {}
        items = {}
    end
    apply()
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

Q.OnChange(function() Strip.Refresh() end)
