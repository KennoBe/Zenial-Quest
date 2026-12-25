local _, NS = ...
-- The rows of the step window: one kind of widget per kind of cell of the layout (UI/StepModel.lua): a creature to target,
-- a use item, a line (objective, note), a caption, "+N more", a heading, a coming step, the last line. R.Draw(frame, cells)
-- puts them in place and reuses them by kind; nothing is secure here, so it works in combat too. The secure buttons of
-- UI/Targets.lua lie over the creatures and items and report the mouse with UI.RowHover and UI.RowTooltip.
-- `frame` is the step window (UI/StepBar.lua) with frame.Drag(widget) = dragging the widget moves the window.
local L, Tx, A, V, M = NS.Labels, NS.Texts, NS.Adapter, NS.View, NS.StepModel
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI
local R = {}
NS.StepRows = R

local G = M.G
local PAD = G.pad
local TIME_W, DIST_W = 52, 50            -- the time of a coming step, the distance of a target row
local PORTRAIT = 20                      -- the creature in a target row
local MAX_NAMES = 12                     -- lines in the tooltip of "+N more"

-- ------------------------------------------------------------------ helpers, shared with the window
-- A one-line text; the caller anchors it (left edge, optional right inset).
function R.Text(parent, role, key, justify)
    local fs = K.Text(parent, "", role, key)
    fs:SetHeight((role == "title" or role == "heading") and 18 or (role == "body" and 16 or 14))
    fs:SetWordWrap(false); fs:SetJustifyH(justify or "LEFT")
    return fs
end
local text = R.Text

-- Another size than the role has: only what is read first in this window; the roles of the shared design stay as they are.
R.SIZE = {zone = 12, goal = 15, fact = 13, chance = 12}
function R.Size(fs, size, height)
    local file, _, flags = fs:GetFont()
    if type(file) == "string" and file ~= "" then fs:SetFont(file, size, flags or "") end
    fs:SetHeight(height)
    return fs
end

function R.Put(fs, parent, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -y) end
end
local put = R.Put

-- Width of the whole text; an estimate while the client has not measured it yet (0 for a text that is there).
function R.TextWidth(fs)
    local width = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth()
    if type(width) == "number" and not A.Secret(width) and width > 0 then return width end
    return #(fs:GetText() or "") * 7
end
local textWidth = R.TextWidth

-- "Collect Plainstrider Beak": the verb quiet before the name, only where the symbol does not say it.
local function withVerb(verb, name)
    if not verb then return name or "" end
    return "|cff" .. Th.PaletteHex("dim") .. verb .. "|r " .. (name or "")
end

-- The creature in a square; without one (or in a client without models) the symbol of the row stays.
function R.Portrait(holder, npc, icon, size)
    if not npc then
        if holder.model then holder.model:Hide() end
        holder.portraitOf = nil
        icon:Show()
        return
    end
    if holder.portraitOf == npc then return end                -- the model is not loaded anew on every update
    if not holder.model then
        local ok, model = pcall(CreateFrame, "PlayerModel", nil, holder)
        if not ok or not model or not model.SetCreature then return icon:Show() end
        model:SetSize(size, size); model:SetPoint("CENTER", holder, "CENTER", 0, 0)
        if model.EnableMouse then model:EnableMouse(false) end
        holder.model = model
        holder:HookScript("OnHide", function(self) self.portraitOf = nil end)      -- the client may drop a hidden model
    end
    holder.portraitOf = npc
    local shown = pcall(holder.model.SetCreature, holder.model, npc)
    holder.model:SetShown(shown); icon:SetShown(not shown)
end

function R.Hover(frame, over)
    frame.hover = frame:CreateTexture(nil, over and "OVERLAY" or "BORDER"); frame.hover:SetAllPoints()
    Th.Tint(frame.hover, "SetColorTexture", "hover", .09); frame.hover:Hide()
end

-- ------------------------------------------------------------------ tooltips
function R.Tooltip(owner, anchor)
    local tip = _G.GameTooltip
    if not tip or type(tip.SetOwner) ~= "function" then return nil end
    tip:SetOwner(owner, anchor or "ANCHOR_RIGHT")
    return tip
end

-- Tooltip of a target, an item or a line: what it is, for what, how likely it drops. waiting = its button follows only
-- after the fight.
function UI.RowTooltip(owner, row, waiting)
    local tip = R.Tooltip(owner, "ANCHOR_BOTTOM")
    if not tip then return end
    if not row then                                              -- a place of the strip that is empty now
        tip:AddLine(L.afterCombat, Th.PaletteColor("warning"))
        return tip:Show()
    end
    if row.kind == "item" then
        if type(tip.SetItemByID) == "function" then pcall(tip.SetItemByID, tip, row.id) else tip:AddLine(row.name, Th.PaletteColor("text")) end
        if row.use then tip:AddLine(Tx.UseItem(row.id, row.target), Th.PaletteColor("goldText")) end
    elseif row.kind == "line" then
        tip:AddLine((row.verb and row.verb .. ": " or "") .. row.text .. (row.count and "  " .. row.count or ""), Th.PaletteColor("text"))
    else
        local step = row.step
        tip:AddLine(row.name or row.npcName or row.title or "", Th.PaletteColor("text"))
        if step then
            tip:AddLine(Tx.StepTitle(step), Th.PaletteColor("textSoft"))
            if step.kind == "O" then tip:AddLine(Tx.QuestName(step.quest), Th.PaletteColor("dim")) end
        end
        if row.source then tip:AddLine(V.ChanceLine(row.value, row.chanceKind), Th.PaletteColor("textSoft")) end
    end
    if waiting then tip:AddLine(L.afterCombat, Th.PaletteColor("warning")) end
    tip:Show()
end

-- Tooltip of a cut group: what is not shown.
function UI.NamesTooltip(owner, rows, title)
    local tip = R.Tooltip(owner, "ANCHOR_BOTTOM")
    if not tip then return end
    if not title and #rows == 0 then return end
    if title then tip:AddLine(title, Th.PaletteColor("dim")) end
    for i, row in ipairs(rows) do
        if i > MAX_NAMES then tip:AddLine(string.format(L.moreTargets, #rows - MAX_NAMES), Th.PaletteColor("dim")); break end
        local name = row.kind and (row.verb and row.verb .. ": " or "") .. (M.TextOf(row) or "") or UI.EntryTitle(row)
        tip:AddLine(name .. (row.kind and row.count and "  " .. row.count or ""), Th.PaletteColor("text"))
    end
    tip:Show()
end

-- The secure button over a row reports the mouse: the row under it answers.
function UI.RowHover(row, on)
    local widget = row and R.widgets and R.widgets[row]
    if not widget then return end
    widget.hover:SetShown(on)
    if widget.edge then Th.Tint(widget.edge, "SetColorTexture", on and "gold" or widget.edgeColour) end
end

local function rowMouse(b)
    b:SetScript("OnEnter", function(self) self.hover:Show(); UI.RowTooltip(self, self.row, A.Combat() and self.row.kind ~= "line") end)
    b:SetScript("OnLeave", function(self) self.hover:Hide(); UI.HideTooltip() end)
end

local MAKE, DRAW = {}, {}

-- ------------------------------------------------------------------ a creature: portrait, name, chance or count, distance
function MAKE.target(frame)
    local b = CreateFrame("Button", nil, frame)
    b:SetHeight(G.target - 2)                                      -- two pixels of air between the rows
    b.fill = b:CreateTexture(nil, "BACKGROUND"); b.fill:SetAllPoints()
    Th.Tint(b.fill, "SetColorTexture", "panelRaised", .7)
    R.Hover(b)
    b.portrait = CreateFrame("Frame", nil, b)
    b.portrait:SetSize(PORTRAIT, PORTRAIT); b.portrait:SetPoint("LEFT", b, "LEFT", 2, 0)
    b.icon = K.Icon(b, "check", 14, "gold"); b.icon:SetPoint("CENTER", b, "LEFT", 2 + PORTRAIT / 2, 0)
    b.dist = text(b, "caption", "dim", "RIGHT"); b.dist:SetWidth(DIST_W); b.dist:SetPoint("RIGHT", b, "RIGHT", -6, 0)
    b.info = R.Size(text(b, "caption", "text", "RIGHT"), R.SIZE.chance, 16)
    b.name = text(b, "body", "text")
    rowMouse(b)
    return b
end
function DRAW.target(frame, b, cell)
    local row = cell.row
    b:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -cell.y); b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -cell.y)
    V.SetGlyph(b.icon, row.type, "gold")
    R.Portrait(b.portrait, row.npc, b.icon, PORTRAIT)
    local far = cell.far and DIST_W + 2 or 0                       -- the same column in every row of the group, also without a distance
    b.info:SetText(row.count or "")
    local room = row.count and math.ceil(textWidth(b.info)) + 2 or 0
    b.info:SetWidth(math.max(1, room))
    b.info:ClearAllPoints(); b.info:SetPoint("RIGHT", b, "RIGHT", -6 - far, 0)
    b.name:SetText(withVerb(row.verb, row.name))
    b.name:ClearAllPoints(); b.name:SetPoint("LEFT", b, "LEFT", G.rowX - PAD, 0)
    b.name:SetPoint("RIGHT", b, "RIGHT", -6 - far - room - 6, 0)
    Th.Tint(b.name, "SetTextColor", row.dim and "dim" or "text"); Th.Tint(b.info, "SetTextColor", row.dim and "dim" or "text")
    b.dist:SetText("")
end

-- ------------------------------------------------------------------ a use item: icon with count and cooldown; the one of
-- the task in full: "Use Foreman's Blackjack" over "on Lazy Peon"
local function read(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok and not A.Secret(a) and not A.Secret(b) then return a, b end
    return nil
end
local function updateItem(b)
    local id = b.row and b.row.id
    if not id then return end
    local count = read(C_Item and C_Item.GetItemCount, id) or read(GetItemCount, id)
    b.count:SetText(type(count) == "number" and count > 1 and tostring(count) or "")
    local start, duration = read(C_Container and C_Container.GetItemCooldown or GetItemCooldown, id)
    if not start or not b.cooldown.SetCooldown then return end     -- withheld in combat: the swipe stays as it is
    if duration and duration > 0 then b.cooldown:SetCooldown(start, duration) elseif b.cooldown.Clear then b.cooldown:Clear() end
end

function MAKE.item(frame)
    local b = CreateFrame("Button", nil, frame)
    b:SetHeight(G.item)
    b.fill = b:CreateTexture(nil, "BACKGROUND"); b.fill:SetAllPoints()
    Th.Tint(b.fill, "SetColorTexture", "panelRaised", .7)
    b.edge = b:CreateTexture(nil, "BORDER"); b.edge:SetPoint("LEFT", b, "LEFT", 0, 0); b.edge:SetSize(G.item, G.item)
    b.edgeColour = "goldDim"; Th.Tint(b.edge, "SetColorTexture", b.edgeColour)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", b.edge, "TOPLEFT", 1, -1); b.icon:SetPoint("BOTTOMRIGHT", b.edge, "BOTTOMRIGHT", -1, 1)
    R.Hover(b, true)
    b.cooldown = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate"); b.cooldown:SetAllPoints(b.icon)
    b.count = K.Text(b, "", "caption", "text"); b.count:SetPoint("BOTTOMRIGHT", b.icon, "BOTTOMRIGHT", -1, 1)
    b.name = text(b, "body", "text"); b.on = text(b, "caption", "dim")
    rowMouse(b)
    return b
end
function DRAW.item(frame, b, cell)
    local item, target = cell.row, cell.wide and cell.row.target or nil
    b:SetPoint("TOPLEFT", frame, "TOPLEFT", cell.x, -cell.y); b:SetWidth(cell.w)
    if item.icon then b.icon:SetTexture(item.icon); b.icon:SetTexCoord(0, 1, 0, 1); b.icon:SetVertexColor(1, 1, 1, item.has and 1 or .5)
    else V.SetGlyph(b.icon, "use", "gold") end
    b.name:SetShown(cell.wide == true); b.on:SetShown(target ~= nil)
    if cell.wide then
        b.name:SetText(item.use and string.format(L.useOne, item.name) or item.name)
        Th.Tint(b.name, "SetTextColor", item.has and "text" or "dim")
        put(b.name, b, G.item + 8, target and 0 or 6, 6)
        b.on:SetText(target and string.format(L.onTarget, target) or "")
        put(b.on, b, G.item + 8, 14, 6)
    end
    updateItem(b)
end
function R.UpdateItems(frame)
    for _, b in ipairs(frame.pools.item) do if b:IsShown() then updateItem(b) end end
end

-- ------------------------------------------------------------------ a line under the card: symbol, text, count
function MAKE.line(frame)
    local b = CreateFrame("Button", nil, frame)
    b:SetHeight(G.line)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    R.Hover(b)
    b.icon = K.Icon(b, "check", 12, "success"); b.icon:SetPoint("CENTER", b, "LEFT", PAD + 12, 0)
    b.text = text(b, "caption", "textSoft")
    b.count = text(b, "caption", "textSoft", "RIGHT"); b.count:SetPoint("RIGHT", b, "RIGHT", -PAD, 0)
    b:SetScript("OnClick", function(self, button) UI.RowClick(self, frame.current.entry, button) end)
    rowMouse(b)
    b:HookScript("OnEnter", function(self) if self.names then UI.NamesTooltip(self, self.names, L.afterAccept) end end)
    return b
end
function DRAW.line(frame, b, cell)
    local row = cell.row
    b.names = cell.rows
    b:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -cell.y); b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -cell.y)
    V.SetGlyph(b.icon, row.glyph, row.colour)
    b.count:SetText(row.count or "")
    local room = row.count and math.ceil(textWidth(b.count)) + 2 or 0
    b.count:SetWidth(math.max(1, room))
    b.text:SetText(withVerb(row.verb, row.text))
    b.text:ClearAllPoints(); b.text:SetPoint("LEFT", b, "LEFT", G.rowX, 0)
    b.text:SetPoint("RIGHT", b, "RIGHT", -PAD - (room > 0 and room + 6 or 0), 0)
    Th.Tint(b.text, "SetTextColor", row.tone); Th.Tint(b.count, "SetTextColor", row.tone)
end

-- ------------------------------------------------------------------ a quiet caption: "After accepting", another zone
function MAKE.caption(frame) return text(frame, "caption", "dim") end
function DRAW.caption(frame, fs, cell)
    fs:SetText(cell.text)
    put(fs, frame, G.rowX, cell.y + (cell.kind == "zone" and 4 or 1), PAD)
end

-- ------------------------------------------------------------------ "+N more" under a group: the tooltip names them, a
-- click opens the group
function MAKE.more(frame)
    local b = CreateFrame("Button", nil, frame)
    b.label = text(b, "caption", "dim"); b.label:SetPoint("LEFT", b, "LEFT", 0, 0)
    b:SetScript("OnEnter", function(self)
        Th.Tint(self.label, "SetTextColor", "goldText")
        if #self.names > 0 then UI.NamesTooltip(self, self.names) end
    end)
    b:SetScript("OnLeave", function(self) Th.Tint(self.label, "SetTextColor", "dim"); UI.HideTooltip() end)
    b:SetScript("OnClick", function(self)
        if not self.group then return end
        if self.less then frame.all = {} else frame.all[self.group] = true end
        UI.RefreshStepBar()
    end)
    return b
end
function DRAW.more(frame, b, cell)
    b.group, b.names, b.less = cell.group, cell.rows, cell.less
    b.label:SetText(cell.less and L.less or string.format(cell.n and "+%d" or L.moreTargets, #cell.rows))
    b:SetSize(cell.w or math.ceil(textWidth(b.label)) + 4, cell.h)
    if cell.right then b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -cell.y)
    else b:SetPoint("TOPLEFT", frame, "TOPLEFT", cell.x or G.rowX, -cell.y) end
end

-- ------------------------------------------------------------------ heading of a group; "Nearby" folds: the arrow, the
-- number and, while it is folded, the names
function MAKE.heading(frame)
    local b = CreateFrame("Button", nil, frame)
    b:SetHeight(G.heading)
    b.icon = K.Icon(b, "chevronRight", 12, "dim"); b.icon:SetPoint("CENTER", b, "LEFT", PAD + 12, 0)
    b.label = text(b, "caption", "muted"); b.label:SetPoint("LEFT", b, "LEFT", G.rowX, 0)
    b.names = text(b, "caption", "dim")
    b.line = b:CreateTexture(nil, "ARTWORK"); b.line:SetHeight(1)  -- the coming steps are set apart from the task of now
    Th.Tint(b.line, "SetColorTexture", "line")
    b.line:SetPoint("TOPLEFT", b, "TOPLEFT", PAD, 4); b.line:SetPoint("TOPRIGHT", b, "TOPRIGHT", -PAD, 4)
    b:SetScript("OnClick", function(self)
        if self.group == "near" then UI.SetNearOpen(not self.open) end
    end)
    b:SetScript("OnEnter", function(self)
        if self.group ~= "near" then return end
        Th.Tint(self.label, "SetTextColor", "goldText")
        UI.NamesTooltip(self, self.rows)
    end)
    b:SetScript("OnLeave", function(self) Th.Tint(self.label, "SetTextColor", "muted"); UI.HideTooltip() end)
    return b
end
function DRAW.heading(frame, b, cell)
    local near = cell.group == "near"
    b.group, b.open, b.rows = cell.group, cell.open, cell.rows
    b:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -cell.y); b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -cell.y)
    b.icon:SetShown(near); b.line:SetShown(not near)
    if near then Th.SetIcon(b.icon, cell.open and "chevronDown" or "chevronRight", "dim") end
    b.label:SetText(near and L.near .. " (" .. #cell.rows .. ")" or L.nextUp)
    local wide = math.ceil(textWidth(b.label)) + 2
    b.label:SetWidth(wide)
    put(b.names, b, G.rowX + wide + 8, (G.heading - 14) / 2, PAD)
    local names = cell.zone or ""
    if near and not cell.open then
        local list = {}
        for i, row in ipairs(cell.rows) do list[i] = row.name end
        names = table.concat(list, ", ")
    end
    b.names:SetText(names)
end

-- ------------------------------------------------------------------ a coming step: symbol (the use item where there is
-- one), verb and name, the NPC or how far it is; in the detailed display a second line with the quest or NPC and the time
MAKE["next"] = function(frame)
    local b = CreateFrame("Button", nil, frame)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    R.Hover(b)
    b.sep = b:CreateTexture(nil, "ARTWORK"); b.sep:SetHeight(1)   -- between two quests
    Th.Tint(b.sep, "SetColorTexture", "lineSoft")
    b.sep:SetPoint("TOPLEFT", b, "TOPLEFT", G.rowX, 0); b.sep:SetPoint("TOPRIGHT", b, "TOPRIGHT", -PAD, 0)
    b.icon = K.Icon(b, "check", 14, "dim"); b.icon:SetPoint("CENTER", b, "TOPLEFT", PAD + 12, -G.row / 2)
    b.title = text(b, "body", "text")
    b.context = text(b, "caption", "dim", "RIGHT"); b.context:SetPoint("TOPRIGHT", b, "TOPRIGHT", -PAD, -5)
    b.detail = text(b, "caption", "dim")
    b.time = text(b, "caption", "dim", "RIGHT"); b.time:SetWidth(TIME_W); b.time:SetPoint("TOPRIGHT", b, "TOPRIGHT", -PAD, -19)
    b:SetScript("OnClick", function(self, button) UI.RowClick(self, self.entry, button) end)
    b:SetScript("OnEnter", function(self) self.hover:Show(); UI.StepTooltip(self, self.entry) end)
    b:SetScript("OnLeave", function(self) self.hover:Hide(); UI.HideTooltip() end)
    return b
end
DRAW["next"] = function(frame, b, cell)
    local row = cell.row
    local step, tall, width = row.entry.step, row.tall == true, frame:GetWidth()
    b.entry, b.step = row.entry, step
    b:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -cell.y); b:SetSize(width, cell.h)
    b.sep:SetShown(row.apart)
    local icon = (row.type == "useitem" or row.type == "use") and M.ItemIcon(step)
    if icon then b.icon:SetTexture(icon); b.icon:SetTexCoord(0, 1, 0, 1); b.icon:SetVertexColor(1, 1, 1, 1)
    else V.SetGlyph(b.icon, row.type, "textSoft") end
    b.title:SetText(withVerb(row.verb, row.title))
    local who = not row.count and (step.kind == "A" or step.kind == "T") and not tall and not row.with and row.detail or nil
    local context = row.count or who or (not tall and row.time) or ""
    if row.with and not tall then                                 -- who has the quest too: instead of the NPC, after the count
        context = context .. (row.count and "  " or "") .. "|cff" .. Th.PaletteHex("accentBlue") .. row.with .. "|r"
    end
    b.context:SetText(context)
    local room = context == "" and 0 or math.min(math.ceil(textWidth(b.context)) + 2, math.floor(width * .34))
    if who then                                                   -- the name of the quest goes before the NPC
        room = math.min(room, math.floor(width - G.rowX - PAD - 8 - textWidth(b.title)))
        if room < 40 then room = 0; b.context:SetText("") end
    end
    b.context:SetWidth(math.max(1, room))
    put(b.title, b, G.rowX, tall and 3 or 4, PAD + (room > 0 and room + 8 or 0))
    b.detail:SetShown(tall); b.time:SetShown(tall)
    if tall then
        put(b.detail, b, G.rowX, 19, PAD + TIME_W + 6)
        b.detail:SetText((row.detail or "") .. (row.with and ((row.detail and ", " or "") .. row.with) or ""))
        b.time:SetText(row.time or "")
    end
end

-- ------------------------------------------------------------------ the last line: more of the coming steps, the whole path
function MAKE.foot(frame)
    local foot = CreateFrame("Frame", nil, frame)
    local function button(onClick)
        local b = CreateFrame("Button", nil, foot)
        b.label = text(b, "caption", "textSoft")
        b:SetScript("OnEnter", function(self)
            Th.Tint(self.label, "SetTextColor", "goldText")
            UI.NamesTooltip(self, self.names or {}, self.head)
        end)
        b:SetScript("OnLeave", function(self) Th.Tint(self.label, "SetTextColor", "textSoft"); UI.HideTooltip() end)
        b:SetScript("OnClick", onClick)
        frame.Drag(b)
        return b
    end
    foot.more = button(function(self)
        if not self.others then return UI.ToggleMore() end
        frame.all.goals, frame.all.near = true, true
        UI.RefreshStepBar()
    end)
    foot.more:SetPoint("TOPLEFT", foot, "TOPLEFT", 0, 0)
    foot.more.icon = K.Icon(foot.more, "chevronDown", 12, "dim"); foot.more.icon:SetPoint("CENTER", foot.more, "LEFT", PAD + 12, 0)
    foot.more.label:SetPoint("LEFT", foot.more, "LEFT", G.rowX, 0)
    foot.path = button(function() UI.OpenPath() end)
    foot.path:SetPoint("TOPRIGHT", foot, "TOPRIGHT", -PAD - 6, 0)
    foot.path.label:SetPoint("RIGHT", foot.path, "RIGHT", 0, 0); foot.path.label:SetJustifyH("RIGHT")
    frame.more, frame.path = foot.more, foot.path
    return foot
end
function DRAW.foot(frame, foot, cell)
    local hidden, others = cell.rows or {}, cell.others and #cell.others > 0 and cell.others or nil
    foot:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -cell.y); foot:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -cell.y)
    foot:SetHeight(cell.h)
    local more, path = foot.more, foot.path
    for _, b in ipairs({more, path}) do b:SetHeight(math.min(cell.h, G.foot - 4)) end
    more:SetShown(cell.open == true or #hidden > 0 or others ~= nil)
    more.others, more.names = others, others or (not cell.open and hidden) or nil
    more.label:SetText(others and string.format(L.moreTargets, #others) or (cell.open and L.fewerSteps or L.moreSteps))
    more.head = not others and #hidden > 0 and string.format(L.stepsLeft, #hidden) or nil
    V.SetGlyph(more.icon, cell.open and "chevronUp" or "chevronDown", "dim")
    more:SetWidth(G.rowX + math.ceil(textWidth(more.label)) + 4)
    path.label:SetText(L.wholePath)
    path.head = cell.total and string.format(cell.total == 1 and L.stepsOne or L.steps, cell.total) or nil
    path:SetWidth(math.ceil(textWidth(path.label)) + 4)
end

-- ------------------------------------------------------------------ drawing
local KIND = {zone = "caption"}
R.KINDS = {"target", "item", "line", "caption", "more", "heading", "next", "foot"}

function R.Draw(frame, cells)
    local used, widgets = {}, {}
    R.widgets = widgets
    for _, cell in ipairs(cells) do
        local kind = KIND[cell.kind] or cell.kind
        local pool = frame.pools[kind]
        local n = (used[kind] or 0) + 1
        used[kind] = n
        local widget = pool[n]
        if not widget then
            widget = MAKE[kind](frame)
            if widget.RegisterForDrag and kind ~= "foot" then frame.Drag(widget) end
            pool[n] = widget
        end
        widget:ClearAllPoints()
        widget.row = cell.row
        if cell.row then widgets[cell.row] = widget end
        DRAW[kind](frame, widget, cell)
        widget:Show()
    end
    for kind, pool in pairs(frame.pools) do
        for i = (used[kind] or 0) + 1, #pool do
            local widget = pool[i]
            widget:Hide()
            widget.row, widget.entry, widget.step = nil, nil, nil
        end
    end
end
