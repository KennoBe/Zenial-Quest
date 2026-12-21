local _, NS = ...
-- Action strip below the step window: buttons for the creatures / NPCs the next steps need and for usable quest items
-- from the bags. A click on a target button targets the unit and gives a wanted creature its raid mark; nothing is
-- marked by hovering or by nameplates (the owner's choice). The mark is the secure macro's own /tm line: addon code
-- must not call SetRaidTarget in Forever (blocked action). The strip and its secure buttons hang on UIParent, never on
-- the step window: a frame with a protected child anchored to it turns protected itself and the window could no longer
-- change its height in combat. In combat nothing secure is touched; changes wait for PLAYER_REGEN_ENABLED.
local Q, Tx, A = NS.Quest, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local tr = NS.Text
local L = {
    talk = tr("Ansprechen", "Talk to"),
    useItem = tr("Benutzen", "Use"),
}

local MAX_TARGETS, MAX_ITEMS, SCAN_STEPS = 3, 3, 8
local MAX_DROPPERS = 2          -- creatures named for one collect objective
local ITEM_SCAN_STEPS = 15      -- quests whose use item is offered: those of the next steps, not only the current one
local PAD, GAP, HEIGHT = 4, 4, 58
local TARGET_W, ITEM_W, ICON = 64, 40, 36
local QUEST_CLASS = 12
-- first target star, second circle, third diamond
local MARKS = {1, 2, 3}

local Strip = {}
UI.ActionStrip = Strip

local window                    -- the step window, set by Attach
local strip                     -- the secure strip, built on the first apply with a window
local targetButtons, itemButtons = {}, {}
local wanted = {list = {}, byNpc = {}}
local items = {}                -- {id, icon}
local appliedHeight = 0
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

-- Creatures that drop the item of an objective, the best yield first (task.yields: "n123" = chance per kill).
local function droppersOf(task)
    local out = {}
    if type(task) ~= "table" or type(task.yields) ~= "table" then return out end
    for key, yield in pairs(task.yields) do
        local id = type(key) == "string" and tonumber(key:match("^n(%d+)$"))
        if id and type(yield) == "number" and yield > 0 then out[#out + 1] = {id = id, yield = yield} end
    end
    table.sort(out, function(a, b) if a.yield ~= b.yield then return a.yield > b.yield end return a.id < b.id end)
    local ids = {}
    for i = 1, math.min(#out, MAX_DROPPERS) do ids[i] = out[i].id end
    return ids
end

-- Up to three creatures / NPCs from the first steps, unique by npc id: the creature of a kill objective, the creatures
-- that drop the item of a collect objective; the first step may also name an NPC to talk to.
local function collectTargets()
    local list, byNpc = {}, {}
    local steps = Q.Steps()
    local function add(npc, talk, step)
        if not npc or byNpc[npc] or #list >= MAX_TARGETS then return end
        local entry = {npc = npc, talk = talk, step = step}
        list[#list + 1] = entry
        byNpc[npc] = entry
        entry.mark = not talk and MARKS[#list] or nil
        entry.name = Tx.TargetName({"n", npc})
    end
    for i = 1, math.min(#steps, SCAN_STEPS) do
        if #list >= MAX_TARGETS then break end
        local step = steps[i]
        if step.kind == "O" then
            local target = step.task and step.task.target
            local npc = npcOf(target)
            if npc then
                add(npc, nil, step)
            elseif type(target) == "table" and target[1] == "i" then
                for _, id in ipairs(droppersOf(step.task)) do add(id, nil, step) end
            end
        elseif (step.kind == "A" or step.kind == "T") and i == 1 then
            add(npcOf(step.site and step.site.who), true, step)
        end
    end
    return list, byNpc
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

-- The use item the game names for each quest of the first steps that is in the log (the quest log's special item,
-- the one Blizzard's tracker shows a button for): {[itemID] = true}.
local function logItems()
    local ids, wantedQuests = {}, {}
    local steps = Q.Steps()
    for i = 1, math.min(#steps, ITEM_SCAN_STEPS) do
        local qid = steps[i].quest
        if qid and qid > 0 then wantedQuests[qid] = true end
    end
    if not next(wantedQuests) then return ids end
    local log = C_QuestLog
    local shown = log and call(log.GetNumQuestLogEntries)
    for index = 1, tonumber(shown) or 0 do                  -- the log by index: no lookup function is needed
        local info = call(log.GetInfo, index)
        if type(info) == "table" and not info.isHeader and wantedQuests[info.questID] then
            local link = call(GetQuestLogSpecialItemInfo, index)
            local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
            if id then ids[id] = true end
        end
    end
    return ids
end

-- Item ids in the bags, each once; quest[id] = true when the game marks the item as a quest item.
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
                if type(info) == "table" and info.isQuestItem == true then quest[id] = true end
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
    local named, fromLog = stepItems(), logItems()
    local ids, questItem = bagItemIds()
    -- the quest's own use item first, then the other usable quest items
    table.sort(ids, function(a, b)
        if (fromLog[a] or false) ~= (fromLog[b] or false) then return fromLog[a] == true end
        return a < b
    end)
    for _, id in ipairs(ids) do
        if #list >= MAX_ITEMS then break end
        if itemSpell(id) then
            local classID = select(6, itemInstant(id))
            if fromLog[id] or named[id] or questItem[id] or classID == QUEST_CLASS then
                list[#list + 1] = {id = id, icon = itemIcon(id)}
            end
        end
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
local function targetMacro(entry)
    local lines = {"/cleartarget [dead]", "/targetexact " .. entry.name}
    local markOn = Q.db and Q.db.ui and Q.db.ui.markTargets ~= false
    if entry.mark and markOn and mayMark() then
        lines[#lines + 1] = "/tm [@target,harm,nodead] " .. entry.mark
    end
    return table.concat(lines, "\n")
end
Strip.TargetMacro = targetMacro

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

local function newButton(isTarget)
    local b = CreateFrame("Button", nil, strip, "SecureActionButtonTemplate")
    -- both: the secure template acts on up or down depending on the ActionButtonUseKeyDown setting
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetSize(isTarget and TARGET_W or ITEM_W, HEIGHT - 2 * PAD)
    b.hover = b:CreateTexture(nil, "BACKGROUND"); b.hover:SetAllPoints()
    Th.Tint(b.hover, "SetColorTexture", "hover", .09); b.hover:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK"); b.icon:SetSize(ICON, ICON)
    b.icon:SetPoint("TOP", b, "TOP", 0, 0)
    if isTarget then
        b.label = K.Text(b, "", "caption", "textSoft")
        b.label:SetPoint("BOTTOM", b, "BOTTOM", 0, 0); b.label:SetWidth(TARGET_W)
        b.label:SetHeight(14); b.label:SetWordWrap(false); b.label:SetJustifyH("CENTER")
    else
        b.count = K.Text(b, "", "caption", "text")
        b.count:SetPoint("BOTTOMRIGHT", b.icon, "BOTTOMRIGHT", -1, 1)
        local cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
        cd:SetAllPoints(b.icon)
        b.cooldown = cd
    end
    b:SetScript("OnEnter", function(self) self.hover:Show(); showTooltip(self) end)
    b:SetScript("OnLeave", function(self)
        self.hover:Hide()
        if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end
    end)
    return b
end

-- Portrait of a creature: the model when the client can show it, else a theme icon.
local function setPortrait(b, entry)
    local shown = false
    if not b.model and CreateFrame then
        local ok, model = pcall(CreateFrame, "PlayerModel", nil, b)
        if ok and model then
            model:SetSize(ICON, ICON); model:SetPoint("TOP", b, "TOP", 0, 0)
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

local function itemCooldown(id)
    local cont = C_Container
    local start, duration = call(cont and cont.GetItemCooldown, id)
    if start == nil then start, duration = call(GetItemCooldown, id) end
    return start, duration
end

local function updateItemButton(b)
    local id = b.itemId
    if not id then return end
    local count = call(C_Item and C_Item.GetItemCount, id) or call(GetItemCount, id)
    b.count:SetText(count and count > 1 and tostring(count) or "")
    if b.cooldown and b.cooldown.SetCooldown then
        local start, duration = itemCooldown(id)
        if start and duration and duration > 0 then b.cooldown:SetCooldown(start, duration)
        elseif b.cooldown.Clear then b.cooldown:Clear() end
    end
end

-- Places the strip just below the step window with an absolute UIParent anchor. Out of combat only.
function Strip.Place()
    if not (strip and window) then return end
    if inCombat() then pending = true; return end
    strip:ClearAllPoints()
    local left, top = call(window.GetLeft, window), call(window.GetTop, window)
    local scale = (call(window.GetEffectiveScale, window) or 1) / (call(UIParent.GetEffectiveScale, UIParent) or 1)
    if left and top then
        strip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * scale, top * scale - (Strip.headerOffset or 26))
    else
        strip:SetPoint("CENTER", UIParent, "CENTER", 360, -40)
    end
    strip:SetFrameStrata(call(window.GetFrameStrata, window) or "MEDIUM")
    strip:SetFrameLevel((call(window.GetFrameLevel, window) or 1) + 5)
end

-- The step window keeps room for the strip under its header: it lays out anew whenever the strip height changes (the
-- strip fills after the window drew, e.g. on bag updates or after combat).
local function setHeight(h)
    if h == appliedHeight then return end
    appliedHeight = h
    if UI.RefreshStepBar then pcall(UI.RefreshStepBar) end
end

local function apply()
    if not (strip and window) then return end
    if inCombat() then pending = true; return end
    pending = false
    local list = {}
    local showTargets = Q.status == "ready" and Q.db and Q.db.ui and Q.db.ui.targetsShown ~= false
    local showItems = Q.status == "ready"
    if showTargets then
        for _, entry in ipairs(wanted.list) do if entry.name then list[#list + 1] = {target = entry} end end
    end
    if showItems then
        for _, it in ipairs(items) do list[#list + 1] = {item = it} end
    end
    local windowShown = window.IsShown and window:IsShown()
    if #list == 0 or not windowShown then
        for _, b in ipairs(targetButtons) do b:Hide() end
        for _, b in ipairs(itemButtons) do b:Hide() end
        strip:Hide(); setHeight(0)
        return
    end
    local x, nt, ni = PAD, 0, 0
    for _, slot in ipairs(list) do
        local b
        if slot.target then
            nt = nt + 1
            b = targetButtons[nt] or newButton(true); targetButtons[nt] = b
            local entry = slot.target
            b.itemId, b.step, b.targetName, b.entry = nil, entry.step, entry.name, entry
            b:SetAttribute("type", "macro")
            b:SetAttribute("macrotext", targetMacro(entry))
            b.label:SetText(entry.name)
            setPortrait(b, entry)
        else
            ni = ni + 1
            b = itemButtons[ni] or newButton(false); itemButtons[ni] = b
            b.itemId, b.step, b.targetName, b.entry = slot.item.id, nil, nil, nil
            b:SetAttribute("type", "item")
            b:SetAttribute("item", "item:" .. slot.item.id)
            if slot.item.icon then b.icon:SetTexture(slot.item.icon); b.icon:SetVertexColor(1, 1, 1) end
            updateItemButton(b)
        end
        b:ClearAllPoints(); b:SetPoint("TOPLEFT", strip, "TOPLEFT", x, -PAD)
        b:Show()
        x = x + (slot.target and TARGET_W or ITEM_W) + GAP
    end
    for i = nt + 1, #targetButtons do targetButtons[i]:Hide() end
    for i = ni + 1, #itemButtons do itemButtons[i]:Hide() end
    strip:SetSize(x - GAP + PAD, HEIGHT)
    Strip.Place()
    strip:Show()
    setHeight(HEIGHT)
end

local function build()
    strip = CreateFrame("Frame", "ZenialQuestActionStrip", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    strip:SetSize(PAD * 2, HEIGHT)
    Th.Panel(strip, "inset")
    strip:Hide()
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
    if Q.status == "ready" then
        wanted.list, wanted.byNpc = collectTargets()
        items = collectItems()
    else
        wanted.list, wanted.byNpc = {}, {}
        items = {}
    end
    apply()
end

local function onEvent(_, event)
    if not Q.db then return end
    if event == "GROUP_ROSTER_UPDATE" or event == "PARTY_LEADER_CHANGED" then apply()        -- mark line on or off
    elseif event == "PLAYER_REGEN_ENABLED" then
        if pending then
            if Q.status == "ready" then items = collectItems() end
            apply()
        end
    elseif event == "BAG_UPDATE_DELAYED" then
        if Q.status == "ready" then items = collectItems() end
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
