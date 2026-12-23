local _, NS = ...
-- Target strip: the secure buttons over the rows of the step window, invisible layers for the click. A click on a creature
-- takes the unit into the target and gives a wanted one its raid mark; a click on an item uses it. Nothing is marked by
-- hovering or by nameplates (the owner's choice). The mark is the secure macro's own /tm line: addon code must not call
-- SetRaidTarget in Forever (blocked action).
-- What is shown and where comes from the layout of the window (UI/StepModel.lua, r.slots); the rows under the buttons are
-- drawn by UI/StepRows.lua. The strip and its buttons hang on UIParent, never on the window: a frame with a protected
-- child anchored to it turns protected itself and the window could no longer change its height in combat.
-- In combat nothing secure is touched. A slot whose button would do something else than the row under it now says
-- (r.slots[i].fits = false), and every button when the window is gone, gets a guard: a plain frame above it that catches
-- the mouse and says "changes after combat". Buttons that still fit stay in use. After the fight the window lays out anew.
local Q, A = NS.Quest, NS.Adapter
local UI = NS.UI or {}
NS.UI = UI

local MARKS = {1, 2, 3, 4, 5}           -- first target star, then circle, diamond, triangle, moon
local ABOVE, GUARD_ABOVE = 10, 30       -- frame levels over the window

local Strip = {}
UI.ActionStrip = Strip

local window                            -- the step window, set by Attach
local strip                             -- parent of the secure buttons
local buttons, guards = {}, {}          -- by slot
local count = 0                         -- buttons in use since the last time outside combat
local current                           -- the layout on the screen, nil without one
local marks = {}                        -- {[npc id] = raid mark}: a creature keeps its mark while it is a target
local placed = {}                       -- place, size and scale of the last placement

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return nil
end

-- ------------------------------------------------------------------ raid marks and macros
local function mayMark()
    if Q.db and Q.db.ui and Q.db.ui.markTargets == false then return false end
    if not call(IsInGroup) then return true end
    return call(UnitIsGroupLeader, "player") == true or call(UnitIsGroupAssistant, "player") == true
end

-- A creature keeps its mark while it stays a target; new ones take the first free mark.
local function assignMarks(slots)
    local kept, used = {}, {}
    for _, s in ipairs(slots) do
        if s.group ~= "item" and not s.row.talk and marks[s.id] and not used[marks[s.id]] then
            kept[s.id] = marks[s.id]; used[marks[s.id]] = true
        end
    end
    for _, s in ipairs(slots) do
        if s.group ~= "item" and not s.row.talk and not kept[s.id] then
            for _, mark in ipairs(MARKS) do
                if not used[mark] then kept[s.id] = mark; used[mark] = true; break end
            end
        end
    end
    marks = kept
end

-- The macro of a target button: a corpse in the target is dropped, /targetexact takes the next unit of the name when the
-- target already has it, and a wanted creature gets its mark (only alive and hostile, only when the player may mark; never
-- somebody to talk to).
local function targetMacro(name, mark)
    local lines = {"/cleartarget [dead]", "/targetexact " .. name}
    if mark and mayMark() then lines[#lines + 1] = "/tm [@target,harm,nodead] " .. mark end
    return table.concat(lines, "\n")
end
Strip.TargetMacro = targetMacro

-- ------------------------------------------------------------------ buttons and guards
local function slotOf(index) return current and current.slots[index] or nil end

local function newButton(index)
    local b = CreateFrame("Button", nil, strip, "SecureActionButtonTemplate")
    -- both: the secure template acts on up or down depending on the ActionButtonUseKeyDown setting
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetScript("OnEnter", function(self)
        local slot = slotOf(index)
        if not slot then return end
        self.over = slot.row
        UI.RowHover(slot.row, true); UI.RowTooltip(self, slot.row)
    end)
    b:SetScript("OnLeave", function(self) UI.RowHover(self.over, false); UI.HideTooltip() end)
    buttons[index] = b
    return b
end

local function newGuard(index)
    local g = CreateFrame("Frame", nil, UIParent)
    g:EnableMouse(true)
    g:SetScript("OnEnter", function(self)
        local slot = slotOf(index)
        UI.RowTooltip(self, slot and slot.row, true)
    end)
    g:SetScript("OnLeave", function() UI.HideTooltip() end)
    g:Hide()
    guards[index] = g
    return g
end

local function set(b, key, value)
    if b.set == nil then b.set = {} end
    if b.set[key] ~= value then b.set[key] = value; b:SetAttribute(key, value) end
end

-- Lays the strip over the window with an absolute UIParent anchor, same size and scale: the buttons then use the offsets
-- of the layout. Out of combat only (the strip is protected through its secure buttons).
function Strip.Place()
    if not (strip and window) or A.Combat() then return end
    local left, top = call(window.GetLeft, window), call(window.GetTop, window)
    local scale = (call(window.GetEffectiveScale, window) or 1) / (call(UIParent.GetEffectiveScale, UIParent) or 1)
    local width, height = window:GetWidth(), window:GetHeight()
    if placed.left == left and placed.top == top and placed.width == width and placed.height == height and placed.scale == scale then return end
    placed.left, placed.top, placed.width, placed.height, placed.scale = left, top, width, height, scale
    strip:SetScale(scale)
    strip:SetSize(width, height)
    strip:ClearAllPoints()
    if left and top then strip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    else strip:SetPoint("CENTER", UIParent, "CENTER", 360, -40) end
    strip:SetFrameStrata(call(window.GetFrameStrata, window) or "MEDIUM")
    strip:SetFrameLevel((call(window.GetFrameLevel, window) or 1) + ABOVE)
end

local function applyButtons()
    local slots = current and current.slots or {}
    assignMarks(slots)
    count = #slots
    for i, s in ipairs(slots) do
        local b = buttons[i] or newButton(i)
        if s.group == "item" then
            set(b, "type", "item"); set(b, "item", "item:" .. s.id)
        else
            set(b, "type", "macro"); set(b, "macrotext", targetMacro(s.row.npcName or s.row.name, not s.row.talk and marks[s.id] or nil))
        end
        b.slot = s
        b:ClearAllPoints(); b:SetPoint("TOPLEFT", strip, "TOPLEFT", s.x, -s.y); b:SetSize(s.w, s.h)
        b:Show()
    end
    for i = count + 1, #buttons do buttons[i]:Hide(); buttons[i].slot = nil end
    for _, g in ipairs(guards) do g:Hide() end
    strip:SetShown(count > 0)
    Strip.Place()
end

-- The guards of a fight: plain frames, so they may appear and go at any time. They stand where the buttons stand: on the
-- strip's place of before the fight, also when the window is hidden.
local function applyGuards()
    for i = 1, count do
        local b, s = buttons[i], slotOf(i)
        local g = guards[i] or newGuard(i)
        local on = not (s and s.fits and s.id == b.slot.id and window:IsShown())
        if on and not g:IsShown() then
            g:SetScale(placed.scale or 1)
            g:SetFrameStrata(call(window.GetFrameStrata, window) or "MEDIUM")
            g:SetFrameLevel((call(window.GetFrameLevel, window) or 1) + GUARD_ABOVE)
            g:SetSize(b.slot.w, b.slot.h)
            g:ClearAllPoints()
            g:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (placed.left or 0) + b.slot.x, (placed.top or 0) - b.slot.y)
        end
        g:SetShown(on)
    end
end

-- ------------------------------------------------------------------ public
-- The window exists: the strip hangs beside it.
function Strip.Attach(parent)
    window = parent
    if strip then return end
    strip = CreateFrame("Frame", "ZenialQuestActionStrip", UIParent)
    strip:SetSize(60, 10)
    strip:Hide()
end

-- The window has drawn a layout (nil: it is hidden or shows no step). Outside combat the buttons follow, in combat the
-- guards do.
function Strip.Apply(layout)
    if not strip then return end
    current = layout
    if A.Combat() then applyGuards() else applyButtons() end
end

-- For a change that the path does not report (the switches in the settings).
function Strip.Refresh() UI.RefreshStepBar() end
Strip.SetExpanded = UI.SetNearOpen
Strip.UpdateDistances = UI.UpdateTargetDistances

-- Whether the square of the card can be clicked now.
function Strip.HasLead()
    local s = slotOf(1)
    return s ~= nil and s.group == "lead" and s.fits == true and strip:IsShown() and buttons[1]:IsShown()
end
function Strip.Buttons() return buttons, guards end
