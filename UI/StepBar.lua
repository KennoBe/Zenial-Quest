local _, NS = ...
-- The step window: what to do now, where, how far, and what comes next. From top to bottom: the head (zone as the choice
-- of the region, level range, own level with a thin experience line), the card of the current step (gold mark at the
-- left, a square with the creature or a symbol, action, name, place or progress, arrow and distance), under it the
-- target strip of UI/Targets.lua, the other objectives and notes, then the next steps as single rows and a line to open
-- more of them or the whole path. What a step says comes from UI/StepView.lua. Three displays (compact, standard,
-- detailed) share this one layout. The card is never cut; a saved height only limits the number of next steps. It only
-- reads NS.Quest; the Blizzard quest tracker is not touched. The helpers for hover, click and the right-click menu
-- (UI.StepTooltip, UI.StepClick, UI.StepMenu) are shared with the path window and the map line.
local Q, L, Tx, A, V = NS.Quest, NS.Labels, NS.Texts, NS.Adapter, NS.View
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local WIDTH_DEFAULT, WIDTH_MIN, WIDTH_MAX = 340, 280, 560
local HEIGHT_MIN, HEIGHT_MAX = 100, 760
local PAD = 12                           -- left and right margin
local TOP_H, META_H, XP_H = 28, 16, 3    -- head: the zone line, the level line, the experience line
local SQUARE, SQUARE_Y = 40, 10          -- the square of the current step and its place under the head
local TEXT_X = PAD + SQUARE + 10         -- texts beside the square
local ROW_X = PAD + 26                   -- texts of every row under the card (as in the target strip)
local SIDE_W = 56                        -- arrow and distance at the right of the card
local NOTE_H, FOOT_H = 17, 26
local ROW_H, ROW_TALL, ZONE_H = 24, 36, 20   -- a next step, the same with its second line, a zone caption
local CONTEXT_W, TIME_W = 118, 52        -- right part of a next step, the time in the detailed display
local ROWS = {compact = 1, standard = 3, detailed = 6}   -- next steps by display
local MORE_ROWS, MAX_ROWS = 10, 14       -- opened with "more steps", with a height of the player's own
local MAX_OBJECTIVES, MAX_EVENTS = 6, 2
local BUTTON, GRIP_SIZE = 22, 12
local MAX_PARTNERS, MENU_PARTNERS = 5, 3 -- names in the tooltip, in the menu
local GRIP = "Interface\\AddOns\\ZenialQuest\\Media\\ResizeGrip.tga"
local FADE = 0.15                        -- the only motion: the new current step fades in
local TICK = 0.25                        -- distance and arrow: a few times per second, not every frame
local SLOW_TICK = 1                      -- distances of the target rows

local bar                                -- built on the first change

local function cfg()
    local ui = Q.db.ui
    if type(ui.stepWindow) ~= "table" then ui.stepWindow = {} end
    return ui.stepWindow
end

-- The display the player chose: "compact", "standard" (default), "detailed".
function UI.Density()
    local d = Q.db and cfg().density
    return ROWS[d] and d or "standard"
end

-- Another display starts from its own number of rows: a height set by hand and the opened lists go.
function UI.SetDensity(density)
    if not (Q.db and ROWS[density]) then return end
    local c = cfg()
    c.density, c.h, c.more, c.targetsOpen = density, nil, nil, nil
    UI.RefreshStepBar()
end

-- Number with a thousands separator (the game's own function when it has one).
local function thousands(n)
    n = math.floor(n + 0.5)
    if type(_G.BreakUpLargeNumbers) == "function" then
        local ok, text = pcall(_G.BreakUpLargeNumbers, n)
        if ok and type(text) == "string" then return text end
    end
    local sep = NS.Text(".", ",")
    local text = tostring(n)
    while true do
        local replaced, found = text:gsub("^(-?%d+)(%d%d%d)", "%1" .. sep .. "%2")
        text = replaced
        if found == 0 then break end
    end
    return text
end

local function mapOf(step)
    local site = V.Goal(step)
    return site and A.MapOfZone(Q.Data(), site.zone) or nil
end

-- Yards and bearing (0 = north, counter-clockwise) from the player to the site of a step, nil when unknown.
local function toSite(step)
    if UI.Arrow then return UI.Arrow.Locate(step) end
    return nil
end

-- ------------------------------------------------------------------ shared interactions
local function shiftDown() return type(IsShiftKeyDown) == "function" and IsShiftKeyDown() end

-- Quest link into the chat line; true when it went in.
function UI.InsertQuestLink(qid)
    if not qid or type(ChatEdit_InsertLink) ~= "function" then return false end
    ChatEdit_InsertLink(Tx.QuestLink(qid))
    return true
end

-- Game waypoint on the site of a step; returns the map id, or nil.
function UI.StepWaypoint(step)
    local site, map = V.Goal(step), mapOf(step)
    if map and site.zx and site.zy then
        A.SetWaypoint(map, site.zx / 100, site.zy / 100)
        return map
    end
end

-- Tooltip of a step (or of a bare quest): the game's quest tooltip, else title, detail and objectives; then the
-- map and place of the step.
function UI.StepTooltip(owner, step, qid)
    local tip = _G.GameTooltip
    if not tip or type(tip.SetOwner) ~= "function" then return end
    qid = qid or (step and step.quest)
    tip:SetOwner(owner, "ANCHOR_RIGHT")
    if not (qid and A.QuestTooltip(tip, qid)) then
        if step then
            tip:AddLine(Tx.StepTitle(step), Th.PaletteColor("text"))
            local detail = Tx.StepDetail(step)
            if detail then tip:AddLine(detail, Th.PaletteColor("textSoft")) end
        elseif qid then
            tip:AddLine(Tx.QuestName(qid), Th.PaletteColor("text"))
        end
        if qid and not (step and step.kind == "A") then
            for _, o in ipairs(A.QuestObjectives(qid)) do tip:AddLine(o.text, Th.PaletteColor(o.finished and "success" or "dim")) end
        end
    end
    local site, map = V.Goal(step), mapOf(step)
    if site and site.zx and site.zy then
        local name = map and A.MapName(map)
        tip:AddLine((name and name .. "  " or "") .. string.format("%.1f, %.1f", site.zx, site.zy), Th.PaletteColor("goldDim"))
    end
    local partners = NS.Group.Of(qid)                        -- who has the quest too
    for i = 1, math.min(#partners, MAX_PARTNERS) do
        tip:AddLine(NS.Group.Line(partners[i]), Th.PaletteColor(partners[i].inGroup and "success" or "accentBlue"))
    end
    if #partners > MAX_PARTNERS then tip:AddLine(string.format(L.moreTargets, #partners - MAX_PARTNERS), Th.PaletteColor("dim")) end
    tip:Show()
end

function UI.HideTooltip()
    if _G.GameTooltip and _G.GameTooltip.Hide then _G.GameTooltip:Hide() end
end

-- Left click: shift puts the quest link into the chat; a quest in the log opens in the quest log; else the
-- waypoint goes to the site and the world map opens there.
function UI.StepClick(step, qid)
    qid = qid or (step and step.quest)
    if qid and shiftDown() then return UI.InsertQuestLink(qid) end
    if qid and A.InLog(qid) then return A.OpenQuest(qid) end
    local map = UI.StepWaypoint(step)
    if map then A.OpenMap(map) end
end

-- Right click: waypoint, leave out the step or the quest, take the last one back; partners: invite, whisper, Community.
function UI.StepMenu(owner, step)
    local menu = _G.MenuUtil
    if not step or type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    pcall(menu.CreateContextMenu, owner, function(_, root)
        root:CreateButton(L.setWaypoint, function() UI.StepWaypoint(step) end)
        root:CreateButton(L.skipStep, function() Q.SkipStep(step.key) end)
        if step.quest then root:CreateButton(L.skipQuest, function() Q.SkipQuest(step.quest) end) end
        if Q.CanUndoSkip() then root:CreateButton(L.undoSkip, function() Q.UndoSkip() end) end
        local partners = NS.Group.Of(step.quest)
        for i = 1, math.min(#partners, MENU_PARTNERS) do
            local p = partners[i]
            if NS.Community.CanInvite(p.key, step.quest) then
                root:CreateButton(string.format(L.invite, p.name), function() NS.Community.Invite(p.key, step.quest) end)
            end
            root:CreateButton(string.format(L.whisper, p.name), function() NS.Community.Whisper(p.key) end)
        end
        if #partners > 0 then root:CreateButton(L.openCommunity, function() NS.Community.Open(step.quest) end) end
    end)
end

-- Click on the region name: automatic, one of the zone blocks that fit the level now, or a dungeon route.
function UI.ZoneMenu(owner)
    local menu = _G.MenuUtil
    if type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    local choices, dungeons = Q.SectionChoices(), Q.DungeonChoices()
    if #choices == 0 and #dungeons == 0 then return end
    local pinned = Q.PinnedSection()
    pcall(menu.CreateContextMenu, owner, function(_, root)
        if root.CreateTitle then root:CreateTitle(L.chooseZone) end
        local function add(text, selected, pick)
            if root.CreateRadio then
                root:CreateRadio(text, function() return selected end, pick)
            else
                root:CreateButton((selected and "> " or "") .. text, pick)
            end
        end
        add(L.zoneAuto, pinned == nil, function() Q.PinSection(nil) end)
        for _, c in ipairs(choices) do
            local names = {}
            for _, z in ipairs(c.zones) do names[#names + 1] = Tx.ZoneName(z) end
            local from, to = math.floor(c.from), math.floor(c.to)
            add(string.format(L.zoneChoice, table.concat(names, ", "), from, to), c.key == pinned,
                function() Q.PinSection(c.key) end)
            if #c.zones > 1 then                     -- each zone of the block on its own
                for i, z in ipairs(c.zones) do
                    local key = c.key .. "@" .. z
                    add("   " .. string.format(L.zoneOnly, names[i]), key == pinned, function() Q.PinSection(key) end)
                end
            end
        end
        if #dungeons > 0 and root.CreateTitle then root:CreateTitle(L.chooseDungeon) end
        for _, d in ipairs(dungeons) do
            add(string.format(L.dungeonChoice, Tx.ZoneName(d.dungeon) or "?", d.count), d.key == pinned,
                function() Q.PinSection(d.key) end)
        end
    end)
end

-- What a click on a row or the current step does, by mouse button.
function UI.RowClick(owner, step, button)
    if not step then return end
    if button == "RightButton" then UI.StepMenu(owner, step) else UI.StepClick(step) end
end

-- Scrolls the step window so that the step is the first of the next steps (used by the map line).
function UI.FocusStep(step)
    if not bar or not step or cfg().collapsed then return end
    for i, s in ipairs(bar.list or {}) do
        if s.key == step.key then bar.offset = i - 1; UI.RefreshStepBar(); return end
    end
end

-- ------------------------------------------------------------------ frame
local function clamp(value, low, high) return math.max(low, math.min(high, value)) end

-- Saved width of the window, inside its limits.
local function windowWidth()
    local w = cfg().w
    return type(w) == "number" and clamp(w, WIDTH_MIN, WIDTH_MAX) or WIDTH_DEFAULT
end

-- The target strip (UI/Targets.lua, its own frame placed over this window), called safely.
local function strip(name, ...)
    local s = UI.ActionStrip
    if type(s) ~= "table" or type(s[name]) ~= "function" then return nil end
    local ok, value = pcall(s[name], ...)
    return ok and value or nil
end

local function placeStrip()
    if bar and type(UI.ActionStrip) == "table" and not UI.ActionStrip.attached then      -- once, when the window exists
        UI.ActionStrip.attached = true
        strip("Attach", bar)
    end
    strip("Place")
end

-- The top edge stays where it is when the height changes (the action strip sits on it): anchor by TOPLEFT.
local function anchorTop(frame)
    local point = frame:GetPoint(1)
    if type(point) == "string" and point:find("^TOP") then return end
    local left, top = frame.GetLeft and frame:GetLeft(), frame.GetTop and frame:GetTop()
    if type(left) == "number" and type(top) == "number" then
        frame:ClearAllPoints(); frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end
end

local function savePosition(frame)
    anchorTop(frame)
    local point, _, relative, x, y = frame:GetPoint(1)
    if type(point) == "string" and type(x) == "number" and type(y) == "number" then
        Q.db.ui.stepBar = {point = point, relative = relative or point, x = x, y = y}
    end
end

local function placeFrame(frame)
    local saved = Q.db.ui.stepBar
    frame:ClearAllPoints()
    if type(saved) == "table" and type(saved.point) == "string" and type(saved.x) == "number" and type(saved.y) == "number" then
        frame:SetPoint(saved.point, UIParent, saved.relative or saved.point, saved.x, saved.y)
        anchorTop(frame)
    else
        frame:SetPoint("TOPLEFT", UIParent, "CENTER", 360 - WIDTH_DEFAULT / 2, 100)   -- right of the middle, never the top left
    end
end

-- Children with a mouse handler of their own still drag the window.
local function draggable(widget, frame)
    widget:RegisterForDrag("LeftButton")
    widget:SetScript("OnDragStart", function()
        if not A.Combat() then frame:StartMoving(); frame.moving = true end   -- the action strip cannot follow in combat
    end)
    widget:SetScript("OnDragStop", function()
        frame.moving = nil
        frame:StopMovingOrSizing(); savePosition(frame); placeStrip()
    end)
end

-- A one-line text; the caller anchors it (left edge, optional right inset).
local function text(parent, role, key, justify)
    local fs = K.Text(parent, "", role, key)
    fs:SetHeight((role == "title" or role == "heading") and 18 or (role == "body" and 16 or 14))
    fs:SetWordWrap(false); fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function put(fs, parent, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -y) end
end

local function line(parent, key)
    local t = parent:CreateTexture(nil, "ARTWORK")
    t:SetHeight(1)
    Th.Tint(t, "SetColorTexture", key)
    return t
end

-- Width of the whole text; an estimate while the client has not measured it yet (0 for a text that is there).
local function textWidth(fs)
    local width = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth()
    if type(width) == "number" and not A.Secret(width) and width > 0 then return width end
    return #(fs:GetText() or "") * 7
end

-- Text in one line, or in two when it does not fit (at most `lines`). Returns the number of lines.
local function fitTitle(fs, value, width, lines, lineHeight)
    fs:SetWordWrap(false); fs:SetText(value or "")
    local two = lines > 1 and textWidth(fs) > width and string.find(value or "", " ", 1, true) ~= nil   -- one word cannot wrap
    fs:SetWordWrap(two)
    if fs.SetMaxLines then fs:SetMaxLines(two and 2 or 1) end
    fs:SetJustifyV(two and "TOP" or "MIDDLE")
    fs:SetHeight(lineHeight * (two and 2 or 1))
    return two and 2 or 1
end

-- A button that is only a text (the line under the next steps).
local function textButton(frame, onClick)
    local b = CreateFrame("Button", nil, frame)
    b:SetHeight(FOOT_H - 4)
    b.label = text(b, "caption", "textSoft")
    b.icon = K.Icon(b, "chevronDown", 12, "dim")
    b:SetScript("OnEnter", function(self) Th.Tint(self.label, "SetTextColor", "goldText") end)
    b:SetScript("OnLeave", function(self) Th.Tint(self.label, "SetTextColor", "textSoft") end)
    b:SetScript("OnClick", onClick)
    draggable(b, frame)
    return b
end

-- One line under the target strip: symbol, text, and a count at the right.
local function newNote(card, i)
    local note = {icon = K.Icon(card, "check", 12, "success"), text = text(card, "caption", "textSoft"),
        count = text(card, "caption", "textSoft", "RIGHT")}
    note.count:SetWidth(44)
    card.notes[i] = note
    return note
end

local function newRow(frame, i)
    local row = CreateFrame("Button", nil, frame)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetSize(windowWidth(), ROW_H)
    row.hover = row:CreateTexture(nil, "BACKGROUND"); row.hover:SetAllPoints()
    Th.Tint(row.hover, "SetColorTexture", "hover", .09); row.hover:Hide()
    row.sep = line(row, "lineSoft")                               -- above the first row of a group
    row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", ROW_X, 0); row.sep:SetPoint("TOPRIGHT", row, "TOPRIGHT", -PAD, 0)
    row.icon = K.Icon(row, "check", 14, "dim")
    row.icon:SetPoint("CENTER", row, "TOPLEFT", PAD + 12, -ROW_H / 2)
    row.title = text(row, "body", "text")
    row.context = text(row, "caption", "dim", "RIGHT")            -- the NPC, or how far the objective is
    row.context:SetPoint("TOPRIGHT", row, "TOPRIGHT", -PAD, -5)
    row.detail = text(row, "caption", "dim")
    row.time = text(row, "caption", "dim", "RIGHT"); row.time:SetWidth(TIME_W)
    row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -PAD, -19)
    row.zone = text(frame, "caption", "dim")                  -- zone caption above the row when the zone changes
    draggable(row, frame)
    row:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
    row:SetScript("OnEnter", function(self) self.hover:Show(); if self.step then UI.StepTooltip(self, self.step) end end)
    row:SetScript("OnLeave", function(self) self.hover:Hide(); UI.HideTooltip() end)
    frame.rows[i] = row
    return row
end

-- The player let go of the grip: the size is saved, the layout follows the saved height.
local function finishSizing(frame)
    if not frame.sizing then return end
    frame:StopMovingOrSizing()
    frame.sizing = nil
    local w, h = frame:GetWidth(), frame:GetHeight()
    if type(w) == "number" and type(h) == "number" then
        local c = cfg()
        c.w = clamp(math.floor(w + 0.5), WIDTH_MIN, WIDTH_MAX)
        c.h = clamp(math.floor(h + 0.5), HEIGHT_MIN, HEIGHT_MAX)
        c.more = nil
    end
    savePosition(frame)
    UI.RefreshStepBar()
    placeStrip()
end

-- Everything that is not needed every minute: the whole path, waypoint, left-out steps, display, settings, hide.
function UI.WindowMenu(owner)
    local menu = _G.MenuUtil
    if type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    pcall(menu.CreateContextMenu, owner, function(_, root)
        local step = Q.Current()
        root:CreateButton(L.wholePath, function() UI.OpenPath() end)
        if step and V.Goal(step) then root:CreateButton(L.setWaypoint, function() UI.StepWaypoint(step) end) end
        if step then root:CreateButton(L.skipStep, function() Q.SkipStep(step.key) end) end
        if Q.CanUndoSkip() then root:CreateButton(L.undoSkip, function() Q.UndoSkip() end) end
        if root.CreateTitle then root:CreateTitle(L.density) end
        for _, d in ipairs({"compact", "standard", "detailed"}) do
            local pick = function() UI.SetDensity(d) end
            if root.CreateRadio then root:CreateRadio(L[d], function() return UI.Density() == d end, pick)
            else root:CreateButton((UI.Density() == d and "> " or "") .. L[d], pick) end
        end
        if root.CreateDivider then root:CreateDivider() end
        root:CreateButton(L.settings, function() UI.OpenSettings() end)
        root:CreateButton(L.hideStepBar, function() UI.CloseStepBar() end)
    end)
end

local function buildHead(frame)
    local head = CreateFrame("Button", nil, frame)
    frame.header = head
    head:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0); head:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    head:SetHeight(TOP_H + META_H + XP_H)
    draggable(head, frame)

    frame.menu = K.IconButton(frame, "chevronDown", BUTTON, function(self) UI.WindowMenu(self) end, L.menu)
    V.SetGlyph(frame.menu.icon, "more", "textSoft")
    frame.fold = K.IconButton(frame, "chevronDown", BUTTON, function() UI.ToggleFold() end, L.foldSteps)
    frame.skip = K.IconButton(frame, "chevronRight", BUTTON, function()
        local step = Q.Current()
        if step then Q.SkipStep(step.key) end
    end, L.skipStep)
    V.SetGlyph(frame.skip.icon, "skip", "textSoft")
    frame.menu:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -4)
    frame.fold:SetPoint("RIGHT", frame.menu, "LEFT", 0, 0)
    frame.skip:SetPoint("RIGHT", frame.fold, "LEFT", 0, 0)
    local level = head.GetFrameLevel and head:GetFrameLevel() or 1            -- above the head, which would take their clicks
    for _, b in ipairs({frame.skip, frame.fold, frame.menu}) do if b.SetFrameLevel then b:SetFrameLevel(level + 3) end end

    -- the zone itself opens the choice of the region: name and arrow react together
    local zone = CreateFrame("Button", nil, head)
    frame.zoneButton = zone
    zone:SetPoint("TOPLEFT", head, "TOPLEFT", 0, 0); zone:SetHeight(TOP_H)
    frame.zone = text(head, "heading", "text")
    frame.zone:SetPoint("LEFT", head, "TOPLEFT", PAD, -(TOP_H / 2 + 1))
    zone.arrow = K.Icon(zone, "chevronDown", 12, "dim")
    zone.arrow:SetPoint("LEFT", frame.zone, "RIGHT", 4, 0)
    zone:SetScript("OnClick", function(self) UI.ZoneMenu(self) end)
    zone:SetScript("OnEnter", function(self)
        if not self.arrow:IsShown() then return end
        Th.Tint(frame.zone, "SetTextColor", "goldText"); Th.Tint(self.arrow, "SetVertexColor", "gold")
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) then return end
        tip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        tip:AddLine(self.full or "", Th.PaletteColor("text")); tip:AddLine(L.chooseZone, Th.PaletteColor("textSoft")); tip:Show()
    end)
    zone:SetScript("OnLeave", function(self)
        Th.Tint(frame.zone, "SetTextColor", "text"); Th.Tint(self.arrow, "SetVertexColor", "dim"); UI.HideTooltip()
    end)
    draggable(zone, frame)

    frame.band = text(head, "caption", "dim"); put(frame.band, head, PAD, TOP_H - 2)
    frame.level = text(head, "caption", "textSoft", "RIGHT")
    frame.level:SetPoint("TOPRIGHT", head, "TOPRIGHT", -PAD, -(TOP_H - 2))
    -- experience: the own part of the level (quiet) and the part the next steps add (gold), as the lower edge of the head
    local xp = CreateFrame("Button", nil, head)
    frame.xp = xp
    xp:SetHeight(META_H + XP_H)
    xp:SetPoint("BOTTOMLEFT", head, "BOTTOMLEFT", 1, 0); xp:SetPoint("BOTTOMRIGHT", head, "BOTTOMRIGHT", -1, 0)
    xp.track = xp:CreateTexture(nil, "BORDER"); xp.track:SetHeight(XP_H)
    xp.track:SetPoint("BOTTOMLEFT", xp, "BOTTOMLEFT", 0, 0); xp.track:SetPoint("BOTTOMRIGHT", xp, "BOTTOMRIGHT", 0, 0)
    Th.Tint(xp.track, "SetColorTexture", "line")
    xp.fill = xp:CreateTexture(nil, "ARTWORK"); xp.fill:SetHeight(XP_H)
    xp.fill:SetPoint("BOTTOMLEFT", xp, "BOTTOMLEFT", 0, 0)
    Th.Tint(xp.fill, "SetColorTexture", "dim", .6)
    xp.gain = xp:CreateTexture(nil, "ARTWORK"); xp.gain:SetHeight(XP_H)
    xp.gain:SetPoint("BOTTOMLEFT", xp.fill, "BOTTOMRIGHT", 0, 0)
    Th.Tint(xp.gain, "SetColorTexture", "gold", .55)
    xp:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner and self.lines) then return end
        tip:SetOwner(self, "ANCHOR_BOTTOM")
        for i, value in ipairs(self.lines) do tip:AddLine(value, Th.PaletteColor(i == 1 and "text" or "textSoft")) end
        tip:Show()
    end)
    xp:SetScript("OnLeave", UI.HideTooltip)
    draggable(xp, frame)
end

local function buildCard(frame)
    local cur = CreateFrame("Button", nil, frame)
    frame.current = cur
    cur.notes = {}
    cur:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cur:SetHeight(SQUARE + 2 * SQUARE_Y)
    draggable(cur, frame)
    cur:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
    cur:SetScript("OnEnter", function(self) if self.step then UI.StepTooltip(self, self.step) end end)
    cur:SetScript("OnLeave", UI.HideTooltip)
    -- the gold mark of the active step: the one strong accent of the window
    cur.mark = cur:CreateTexture(nil, "ARTWORK"); cur.mark:SetWidth(3)
    cur.mark:SetPoint("TOPLEFT", cur, "TOPLEFT", 1, -SQUARE_Y)
    cur.mark:SetHeight(SQUARE)
    Th.Tint(cur.mark, "SetColorTexture", "gold")
    -- the square: symbol of the step; the secure target button of the strip lies over it when there is a creature
    cur.square = CreateFrame("Frame", nil, cur)
    cur.square:SetSize(SQUARE, SQUARE); cur.square:SetPoint("TOPLEFT", cur, "TOPLEFT", PAD, -SQUARE_Y)
    cur.square.edge = cur.square:CreateTexture(nil, "BACKGROUND"); cur.square.edge:SetAllPoints()
    Th.Tint(cur.square.edge, "SetColorTexture", "edge")
    cur.square.fill = cur.square:CreateTexture(nil, "BORDER")
    cur.square.fill:SetPoint("TOPLEFT", cur.square, "TOPLEFT", 1, -1); cur.square.fill:SetPoint("BOTTOMRIGHT", cur.square, "BOTTOMRIGHT", -1, 1)
    Th.Tint(cur.square.fill, "SetColorTexture", "inset")
    cur.glyph = K.Icon(cur.square, "check", 24, "gold"); cur.glyph:SetPoint("CENTER", cur.square, "CENTER", 0, 0)

    frame.lead = text(cur, "caption", "goldDim")
    frame.title = text(cur, "heading", "goldText")
    frame.where = text(cur, "caption", "textSoft")
    frame.progress = K.ProgressBar(cur, {width = 100, height = 6})
    frame.count = text(cur, "caption", "text", "RIGHT"); frame.count:SetWidth(SIDE_W)
    frame.arrow = K.Icon(cur, "chevronRight", 18, "gold")
    frame.arrow:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -(SQUARE_Y - 4))
    frame.distance = text(cur, "caption", "goldBright", "RIGHT"); frame.distance:SetWidth(SIDE_W + 10)
    frame.distance:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -(SQUARE_Y + 14))
    frame.status = K.Text(cur, "", "body", "textSoft")            -- instead of the card: planning, nothing left, no data
    frame.status:SetJustifyH("LEFT"); frame.status:SetJustifyV("TOP"); frame.status:SetWordWrap(true); frame.status:Hide()
end

local function build()
    local frame = CreateFrame("Frame", "ZenialQuestStepBar", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar = frame
    frame.laying = true                                      -- the strip attaches below: no layout before all is there
    frame.offset, frame.rows = 0, {}
    frame:SetSize(windowWidth(), 120)
    frame:SetFrameStrata("MEDIUM"); frame:SetMovable(true); frame:SetClampedToScreen(true)
    frame:SetResizable(true)
    if frame.SetResizeBounds then frame:SetResizeBounds(WIDTH_MIN, HEIGHT_MIN, WIDTH_MAX, HEIGHT_MAX)
    elseif frame.SetMinResize then frame:SetMinResize(WIDTH_MIN, HEIGHT_MIN); frame:SetMaxResize(WIDTH_MAX, HEIGHT_MAX) end
    frame:EnableMouse(true); frame:EnableMouseWheel(true)
    Th.Panel(frame, "surface")
    draggable(frame, frame)
    placeFrame(frame)
    frame:SetScript("OnMouseWheel", function(self, delta)
        if cfg().collapsed then return end
        self.offset = (self.offset or 0) - delta             -- wheel up: earlier steps
        UI.RefreshStepBar()
    end)
    frame:SetScript("OnSizeChanged", function(self)          -- while the grip is held the layout follows the size
        if self.sizing and not self.laying then UI.RefreshStepBar() end
    end)
    buildHead(frame)
    buildCard(frame)

    -- under the next steps: open more of them, open the whole path
    frame.listLine = line(frame, "line")
    frame.more = textButton(frame, function()
        cfg().more = not cfg().more or nil
        UI.RefreshStepBar()
    end)
    frame.more.icon:SetPoint("LEFT", frame.more, "LEFT", 6, 0); frame.more.label:SetPoint("LEFT", frame.more, "LEFT", 26, 0)
    frame.path = textButton(frame, function() UI.OpenPath() end)
    frame.path.icon:Hide()
    frame.path.label:SetPoint("RIGHT", frame.path, "RIGHT", 0, 0); frame.path.label:SetJustifyH("RIGHT")

    -- grip bottom right: drag to change the size (not in combat: the action strip cannot follow)
    local grip = CreateFrame("Button", nil, frame)
    frame.grip = grip
    grip:SetSize(GRIP_SIZE, GRIP_SIZE)
    grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    if frame.GetFrameLevel and grip.SetFrameLevel then grip:SetFrameLevel(frame:GetFrameLevel() + 10) end
    grip.tex = grip:CreateTexture(nil, "OVERLAY"); grip.tex:SetAllPoints()
    grip.tex:SetTexture(GRIP)
    Th.Tint(grip.tex, "SetVertexColor", "edge")
    grip:SetScript("OnEnter", function(self) Th.Tint(self.tex, "SetVertexColor", "gold") end)
    grip:SetScript("OnLeave", function(self) Th.Tint(self.tex, "SetVertexColor", "edge") end)
    grip:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" or A.Combat() then return end
        frame.sizing = true
        frame:StartSizing("BOTTOMRIGHT")
    end)
    grip:SetScript("OnMouseUp", function() finishSizing(frame) end)

    -- experience: the line follows the game's events, the layout is not touched; after combat what waited is laid out
    frame.events = CreateFrame("Frame")
    for _, name in ipairs({"PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "PLAYER_REGEN_ENABLED"}) do
        pcall(frame.events.RegisterEvent, frame.events, name)
    end
    frame.events:SetScript("OnEvent", function(_, event)
        if event ~= "PLAYER_REGEN_ENABLED" then return UI.UpdateStepBarXp() end
        if frame.waiting then UI.RefreshStepBar() end
    end)

    local since, slow = 0, 0
    frame:SetScript("OnUpdate", function(self, elapsed)
        if self.moving then placeStrip() end                 -- the action strip follows the window while it is dragged
        since = since + elapsed
        if since < TICK then return end
        slow = slow + since
        since = 0
        UI.UpdateStepBarArrow()
        if slow >= SLOW_TICK then
            slow = 0
            strip("UpdateDistances")
        end
    end)
    placeStrip()                                             -- the window is complete: the strip attaches to it
    frame.laying = nil
    return frame
end

-- Distance and arrow of the current step. Another zone changes what the card says (place or progress): new layout.
function UI.UpdateStepBarArrow()
    if not bar or not bar:IsShown() then return end
    local map = A.Position()
    if map and map ~= bar.map then
        local moved = bar.map ~= nil
        bar.map = map
        if moved then return UI.RefreshStepBar() end
    end
    local step = bar.step
    local distance, bearing = nil, nil
    if step then distance, bearing = toSite(step) end
    if not distance then
        bar.distance:SetText(""); bar.arrow:Hide()
        return
    end
    bar.distance:SetText(string.format(L.yards, math.floor(distance + 0.5)))
    local facing = A.Facing()
    if facing and bar.arrow.SetRotation then
        -- the glyph points right: a quarter turn up, then the angle of the target against the way we look
        bar.arrow:SetRotation(bearing - facing + math.pi / 2)
        bar.arrow:Show()
    else
        bar.arrow:Hide()
    end
end

-- ------------------------------------------------------------------ experience
-- "7 steps to level 8, about 31 min": from now to the first step that reaches the next full level.
local function stepsToLevel(steps, level)
    for j, step in ipairs(steps) do
        if step.level and step.level >= level + 1 then
            if not (steps[1].at and step.at) then return nil end
            return string.format(j == 1 and L.stepsToLevelOne or L.stepsToLevelMany, j, level + 1, V.About(step.at - steps[1].at))
        end
    end
    return nil
end

-- The level line of the head: own level with percent, the line's part the character has, the part the next steps add
-- (the level at the end of the third step, at most the end of this level). What is missing stands in the tooltip. Own
-- frames and texts only; the events call it without a new layout.
function UI.UpdateStepBarXp()
    local frame = bar
    if not (frame and frame.xp) then return end
    local p = A.Player()
    local shown = frame.step ~= nil and p.xpMax > 0
    frame.xp.fill:SetShown(shown)
    if not shown then
        frame.xp.gain:Hide()
        frame.level:SetText(frame.step ~= nil and string.format(L.level, p.level) or "")
        frame.xp.lines = nil
        return
    end
    local own = clamp(p.xp / p.xpMax, 0, 1)
    local steps = Q.Steps()
    local gain, counted = 0, 0
    for i = math.min(3, #steps), 2, -1 do                    -- the third step, else the last one with a level
        local level = steps[i].level
        if level then
            gain = clamp(math.min(level, p.level + 1) - (p.level + own), 0, 1 - own)
            counted = i - 1
            break
        end
    end
    local inner = math.max(0, (frame:GetWidth() or windowWidth()) - 2)
    local fill = math.floor(inner * own + 0.5)
    local add = math.min(math.floor(inner * gain + 0.5), math.max(0, inner - fill))
    frame.xp.fill:SetWidth(math.max(0.001, fill))
    frame.xp.gain:SetWidth(math.max(0.001, add)); frame.xp.gain:SetShown(add > 0)
    frame.level:SetText(string.format(L.levelNow, p.level, math.floor(own * 100)))
    local lines = {string.format(L.xpNow, thousands(p.xp), thousands(p.xpMax), thousands(math.max(0, p.xpMax - p.xp)))}
    local percent = math.floor(gain * 100 + 0.5)
    if percent > 0 then
        lines[#lines + 1] = counted == 1 and string.format(L.xpGainOne, percent) or string.format(L.xpGainMany, counted, percent)
    end
    lines[#lines + 1] = stepsToLevel(steps, p.level)
    frame.xp.lines = lines
end

-- ------------------------------------------------------------------ content
-- Zones of the current route section (the first zone with a site as fallback), at most two, separated by a comma.
local function headerZones(step)
    local section = Q.route and Q.route.section
    local zones = section and section.zones
    if not (zones and #zones > 0) then
        local first = step and step.site and step.site.zone
        if not first then
            for _, s in ipairs(Q.Steps()) do if s.site then first = s.site.zone; break end end
        end
        zones = first and {first} or {}
    end
    local names, seen = {}, {}
    for _, z in ipairs(zones) do
        local name = Tx.ZoneName(z)
        if name and not seen[name] and #names < 2 then seen[name] = true; names[#names + 1] = name end
    end
    return table.concat(names, ", ")
end

local function fillHead(frame, step, width, density)
    local compact = density == "compact"
    local height = compact and (TOP_H + XP_H) or (TOP_H + META_H + XP_H)
    frame.header:SetHeight(height)
    frame.xp:SetHeight(compact and XP_H + 4 or META_H + XP_H)
    frame.band:SetShown(not compact); frame.level:SetShown(not compact)
    frame.skip:SetShown(step ~= nil)
    local name = step and headerZones(step) or L.title
    if name == "" then name = L.title end
    frame.zoneButton.full = name
    frame.zone:SetText(name)
    local choice = #Q.SectionChoices() > 0 or #Q.DungeonChoices() > 0
    frame.zoneButton.arrow:SetShown(choice)
    local room = width - PAD - 6 - 3 * BUTTON - 4 - (choice and 16 or 0)
    local wide = math.min(room, math.ceil(textWidth(frame.zone)) + 2)
    frame.zone:SetWidth(wide)
    frame.zoneButton:SetWidth(PAD + wide + (choice and 20 or 0))
    local section = Q.route and Q.route.section
    local from, to = section and section.from, section and section.to
    from, to = type(from) == "number" and math.floor(from), type(to) == "number" and math.floor(to)
    frame.band:SetText(step and from and to and to > 0 and string.format(L.levelRange, math.max(1, from), to) or "")
    return height
end

local function allDone(goals)
    for _, o in ipairs(goals) do if not o.finished then return false end end
    return #goals > 0
end

-- What stands under the target strip: {glyph, colour, text, count, tone}. The other objectives of the quest, for the
-- turn-in that all of them are done, what to do on the way before the step, a group quest and who has it too.
local function notesOf(step, density)
    local out = {}
    local function add(glyph, colour, value, count, tone)
        out[#out + 1] = {glyph = glyph, colour = colour, text = value, count = count, tone = tone or "textSoft"}
    end
    local route = Q.route
    if step.kind == "A" and route and route.logUsed and route.logMax and route.logUsed >= route.logMax then
        add("warning", "warning", string.format(L.logFull, route.logUsed, route.logMax))
    end
    local goals, preview = {}, false
    if step.quest then
        goals = (step.kind ~= "A" or A.InLog(step.quest)) and A.QuestObjectives(step.quest) or {}
        if #goals == 0 and (step.kind == "O" or (step.kind == "A" and density == "detailed")) then
            goals, preview = Tx.QuestGoals(step.quest), true    -- not in the log yet: what the quest will ask for
        end
    end
    if step.kind == "T" and allDone(goals) then
        add("check", "success", L.allGoalsDone)
    elseif not step.lead then
        local shown = 0
        for i, o in ipairs(goals) do
            local index = o.index or i
            local own = step.kind == "O" and index == step.obj
            if not own and shown < MAX_OBJECTIVES and not strip("Covers", step.quest, index) then
                shown = shown + 1
                -- the game's line ends in "3/10"; the count stands at the right instead
                local value = o.text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")
                local count
                if o.need > 1 then
                    count = preview and tostring(o.need) or ((o.finished and o.need or o.done) .. "/" .. o.need)
                end
                add(o.finished and "check" or "open", o.finished and "success" or "dim", value, count,
                    (o.finished or preview) and "dim" or "textSoft")
            end
        end
    end
    local events = 0
    for _, ev in ipairs(step.before or {}) do
        local value = Tx.EventText(ev)
        local travel = ev.e == "travel" or ev.e == "hearth"
        if value and events < MAX_EVENTS and not (step.lead and travel) then      -- the card itself shows the way then
            events = events + 1
            add(V.EventGlyph(ev), ev.gap and "warning" or "goldDim", value)
        end
    end
    local heavy, with = V.Heavy(step.quest), NS.Group.Short(step.quest)
    if heavy or (with and density ~= "compact") then
        local value = heavy and (heavy == "dungeon" and L.dungeonQuest or L.groupQuest) or nil
        if with then value = value and (value .. ", " .. with) or with end
        add(heavy == "dungeon" and "dungeon" or "group", heavy and "warning" or "accentBlue", value)
    end
    return out
end

-- Fills the card. The head of it (square, action, name, place or progress) has a fixed place for the strip; in combat
-- it keeps the height it had, because the strip cannot move. Returns the height of the whole card.
local function fillCard(frame, step, width, density, headHeight)
    local cur, view = frame.current, V.Card(step)
    local fighting = A.Combat() and frame.cardHead ~= nil
    V.SetGlyph(cur.glyph, view.type, "gold")
    frame.lead:SetText(view.forQuest and string.format(L.forQuest, view.verb, view.forQuest) or view.verb)
    local side = view.site and SIDE_W + PAD + 6 or PAD
    put(frame.lead, cur, TEXT_X, SQUARE_Y - 2, side)
    local lines = fitTitle(frame.title, view.title, width - TEXT_X - side, fighting and frame.titleLines or 2, 16)
    put(frame.title, cur, TEXT_X, SQUARE_Y + 12, side)
    local y = SQUARE_Y + 12 + 16 * lines + 3
    local counted = view.need ~= nil and view.need > 1
    local where = view.place
    if counted and view.have > 0 then where = nil end          -- on the way the place, on the spot the progress
    frame.count:SetShown(counted)
    if counted then
        frame.count:SetText(view.have .. " / " .. view.need)
        frame.count:ClearAllPoints(); frame.count:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -y)
    end
    frame.where:SetText(where or ""); frame.where:SetShown(where ~= nil)
    if where then put(frame.where, cur, TEXT_X, y, counted and SIDE_W + PAD + 6 or PAD) end
    frame.progress:SetShown(counted and not where)
    if counted and not where then
        frame.progress:ClearAllPoints(); frame.progress:SetPoint("TOPLEFT", cur, "TOPLEFT", TEXT_X, -(y + 4))
        frame.progress:SetBarWidth(width - TEXT_X - SIDE_W - PAD - 6); frame.progress:SetValue(view.have, view.need)
    end
    local head = math.max(SQUARE_Y + SQUARE, y + ((where or counted) and 14 or 0)) + 8
    if fighting then head = frame.cardHead else frame.cardHead, frame.titleLines = head, lines end
    cur.mark:SetHeight(head - SQUARE_Y - 8)
    strip("SetFrame", PAD, headHeight + SQUARE_Y, PAD, head - SQUARE_Y)
    strip("Refresh")
    local room = strip("Height") or 0
    y = head + room

    local notes = notesOf(step, density)
    if room > 0 and #notes > 0 then y = y + 3 end
    for i, n in ipairs(notes) do
        local note = cur.notes[i] or newNote(cur, i)
        local open = n.glyph == "open"
        V.SetGlyph(note.icon, open and "dot" or n.glyph, n.colour)
        note.icon:SetSize(open and 10 or 12, open and 10 or 12)
        note.icon:ClearAllPoints(); note.icon:SetPoint("CENTER", cur, "TOPLEFT", PAD + 12, -(y + 7))
        note.icon:Show()
        note.text:SetText(n.text); Th.Tint(note.text, "SetTextColor", n.tone)
        put(note.text, cur, ROW_X, y, n.count and PAD + 48 or PAD); note.text:Show()
        note.count:SetText(n.count or ""); note.count:SetShown(n.count ~= nil)
        Th.Tint(note.count, "SetTextColor", n.tone)
        note.count:ClearAllPoints(); note.count:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -y)
        y = y + NOTE_H
    end
    for i = #notes + 1, #cur.notes do
        local note = cur.notes[i]
        note.icon:Hide(); note.text:Hide(); note.count:Hide()
    end
    return y + (#notes > 0 and 5 or (room > 0 and 3 or 0))
end

local function showCard(frame, shown)
    local cur = frame.current
    cur.mark:SetShown(shown); cur.square:SetShown(shown)
    frame.lead:SetShown(shown); frame.title:SetShown(shown)
    frame.status:SetShown(not shown)
    if shown then return end
    frame.where:Hide(); frame.count:Hide(); frame.progress:Hide(); frame.arrow:Hide(); frame.distance:SetText("")
    for _, note in ipairs(cur.notes) do note.icon:Hide(); note.text:Hide(); note.count:Hide() end
    for _, row in ipairs(frame.rows) do row.step = nil; row:Hide(); row.zone:Hide() end
    frame.more:Hide(); frame.listLine:Hide()
end

local function showStatus(frame, message, density, width, path)
    frame.step, frame.currentKey, frame.cardHead = nil, nil, nil
    local cur = frame.current
    cur.step = nil
    local top = fillHead(frame, nil, width, "compact")
    showCard(frame, false)
    frame.fold:Hide()
    UI.UpdateStepBarXp()
    frame.status:SetWidth(width - 2 * PAD)
    put(frame.status, cur, PAD, 10)
    frame.status:SetText(message)
    local lines = math.max(1, math.ceil(textWidth(frame.status) / (width - 2 * PAD - 10)))
    frame.status:SetHeight(lines * 15)
    local height = lines * 15 + 20
    cur:ClearAllPoints(); cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -top)
    cur:SetWidth(width); cur:SetHeight(height)
    frame.path:SetShown(path)
    if path then
        frame.path.label:SetText(L.wholePath)
        frame.path:ClearAllPoints(); frame.path:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD - 6, -(top + height))
        frame.path:SetWidth(math.ceil(textWidth(frame.path.label)) + 4)
    end
    strip("Refresh")
    if not frame.sizing then frame:SetHeight(top + height + (path and FOOT_H or 0)) end
end

local STATUS_TEXT = {planning = "planning", loading = "planning", nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"}

-- Instances: the window is out of the way there (setting, on), unless the path itself leads into dungeons or the player
-- asked for it with the minimap icon. The wish ends with the next loading screen.
local shownInside = false
local function outOfPlace()
    if Q.db.ui.hideInstances == false then return false end
    local kind = A.Instance()
    if not kind then return false end
    return not (kind == "party" and Q.Option("dungeons") == true)
end
local function hiddenByInstance() return not shownInside and outOfPlace() end

-- Shows or hides the step window (and with it the action strip); the same switch as in the settings.
function UI.SetStepBarShown(shown)
    if not Q.db then return end
    Q.db.ui.stepBarShown = shown and true or false
    if shown and outOfPlace() then shownInside = true end    -- switched on inside: the player wants to see it there
    UI.RefreshStepBar()
    strip("Refresh")
end

-- Folds the next steps away or shows them again (saved per account).
function UI.ToggleFold()
    cfg().collapsed = not cfg().collapsed or nil
    UI.RefreshStepBar()
end

-- "Hide window" of the menu: in an instance it only ends the wish to see it there, the setting stays.
function UI.CloseStepBar()
    if not Q.db then return end
    if not outOfPlace() then
        UI.SetStepBarShown(false)
        return A.Print(L.hideStepBarHint)
    end
    shownInside = false
    UI.RefreshStepBar()
end

function UI.ToggleStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown ~= false and outOfPlace() then   -- inside the click counts for this instance only
        shownInside = not shownInside
        UI.RefreshStepBar()
        return
    end
    UI.SetStepBarShown(Q.db.ui.stepBarShown == false)
end

-- Fills one next step at y; `before` = the step above it in the list. Returns the y under it.
local function fillRow(frame, row, step, before, current, width, y, tall)
    local zone = step.site and step.site.zone
    local above = before.lead and before.lead.site or before.site
    local caption = zone ~= nil and above ~= nil and above.zone ~= nil and zone ~= above.zone
    row.zone:SetShown(caption)
    if caption then
        row.zone:SetText(Tx.ZoneName(zone) or "")
        put(row.zone, frame, ROW_X, y + 5, PAD)
        y = y + ZONE_H
    end
    row.step = step
    row:ClearAllPoints(); row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -y)
    row:SetSize(width, tall and ROW_TALL or ROW_H)
    row.sep:SetShown(not caption and before ~= current and not V.Together(before, step))
    local kind = V.Type(step)
    local item = kind == "use" and strip("QuestItemIcon", step.quest)      -- the use item instead of the symbol
    if item then
        row.icon:SetTexture(item); row.icon:SetTexCoord(0, 1, 0, 1); row.icon:SetVertexColor(1, 1, 1, 1)
    else
        V.SetGlyph(row.icon, kind, "textSoft")
    end
    row.title:SetText(V.Title(step))
    local with, count = NS.Group.Short(step.quest), V.Count(step)
    local context = count or ((step.kind == "A" or step.kind == "T") and not tall and not with and V.Detail(step)) or ""
    if with and not tall then                                 -- who has the quest too: instead of the NPC, after the count
        context = context .. (count and "  " or "") .. "|cff" .. Th.PaletteHex("accentBlue") .. with .. "|r"
    end
    row.context:SetText(context)
    local room = context == "" and 0 or math.min(math.ceil(textWidth(row.context)) + 2, math.max(CONTEXT_W, math.floor(width * .34)))
    row.context:SetWidth(math.max(1, room))
    put(row.title, row, ROW_X, tall and 3 or 4, PAD + (room > 0 and room + 8 or 0))
    row.detail:SetShown(tall); row.time:SetShown(tall)
    if tall then
        put(row.detail, row, ROW_X, 19, PAD + TIME_W + 6)
        local detail = V.Detail(step)
        row.detail:SetText((detail or "") .. (with and ((detail and ", " or "") .. with) or ""))
        local seconds = step.at and current.at and step.at - current.at
        row.time:SetText(seconds and seconds >= 30 and string.format("+%d min", math.floor(seconds / 60 + .5)) or "")
    end
    row:Show()
    return y + (tall and ROW_TALL or ROW_H)
end

function UI.RefreshStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown == false or hiddenByInstance() then
        if bar then bar:Hide() end
        return
    end
    local frame = bar or build()
    if frame.laying then return end                          -- own changes must not start another layout
    frame.laying = true
    frame:Show()
    -- width and display would move the strip: not in combat
    local fighting = A.Combat()
    local density = fighting and frame.density or UI.Density()
    frame.density, frame.waiting = density, fighting or nil
    Th.Tint(frame, "SetBackdropColor", "panel", cfg().alpha or 0.92)
    if not frame.sizing and not fighting then frame:SetWidth(windowWidth()) end
    local width = frame:GetWidth()
    local key = STATUS_TEXT[Q.status]
    local step = not key and Q.Current() or nil
    if not step then
        showStatus(frame, not key and Tx.FullLog(Q.route) or L[key or "done"], density, width, key == nil and #Q.OffPath() > 0)
        frame.laying = nil
        return
    end

    local cur = frame.current
    if frame.currentKey ~= step.key then
        frame.currentKey = step.key
        frame.offset = 0
        if not fighting then Th.Reveal(cur, 0, FADE) end
    end
    frame.step, cur.step = step, step
    local top = fillHead(frame, step, width, density)
    UI.UpdateStepBarXp()
    showCard(frame, true)
    cur:ClearAllPoints(); cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -top)
    local cardHeight = fillCard(frame, step, width, density, top)
    cur:SetWidth(width); cur:SetHeight(cardHeight)
    top = top + cardHeight

    -- the next steps: by the display, opened with "more steps", or as many as the player's own height has room for. When
    -- the way starts with a flight or the hearthstone the step itself is the first of them.
    local steps, c = Q.Steps(), cfg()
    local list = {}                                          -- an objective that is a target row above is not named twice
    for i = step.lead and 1 or 2, #steps do
        local s = steps[i]
        if not (s.kind == "O" and s.quest == step.quest and strip("Covers", s.quest, s.obj)) then list[#list + 1] = s end
    end
    frame.list = list
    local total = #list
    local collapsed, more, tall = c.collapsed == true, c.more == true, density == "detailed"
    local limit = frame.sizing and frame:GetHeight() or (not more and c.h) or nil
    local want = limit and MAX_ROWS or (more and MORE_ROWS or ROWS[density])
    local offset = math.max(0, math.min(frame.offset or 0, total - 1))
    if not limit then offset = math.max(0, math.min(offset, total - want)) end
    frame.offset = offset
    frame.fold:SetShown(total > 0)
    -- the fold button: open list = arrow down, folded = arrow right (as the sections of the path window)
    Th.SetIcon(frame.fold.icon, collapsed and "chevronRight" or "chevronDown", "textSoft")
    frame.fold.zenialTooltip = collapsed and L.unfoldSteps or L.foldSteps
    local y, count = top + 4, 0
    if not collapsed then
        for i = 1, math.min(want, total - offset) do
            local index = offset + i
            local before = list[index - 1] or step
            if limit and y + (tall and ROW_TALL or ROW_H) + ZONE_H + FOOT_H > limit then break end
            count = i
            y = fillRow(frame, frame.rows[i] or newRow(frame, i), list[index], before, step, width, y, tall)
        end
    end
    for i = count + 1, #frame.rows do
        local row = frame.rows[i]
        row.step = nil; row:Hide(); row.zone:Hide()
    end
    -- under them the two ways to see more; folded away they go with the list
    frame.listLine:SetShown(not collapsed)
    frame.more:SetShown(not collapsed and (more or count < total)); frame.path:SetShown(not collapsed)
    if collapsed then
        y = top + 2
    else
        put(frame.listLine, frame, 1, top, 1)
        frame.more.label:SetText(more and L.fewerSteps or L.moreSteps)
        V.SetGlyph(frame.more.icon, more and "chevronUp" or "chevronDown", "dim")
        frame.path.label:SetText(L.wholePath .. " (" .. #steps .. ")")
        put(frame.more, frame, PAD, y + 1)
        frame.more:SetWidth(30 + math.ceil(textWidth(frame.more.label)))
        frame.path:ClearAllPoints(); frame.path:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD - 6, -(y + 1))
        frame.path:SetWidth(math.ceil(textWidth(frame.path.label)) + 4)
        y = y + FOOT_H
    end
    if not frame.sizing then frame:SetHeight(y) end
    frame.laying = nil
    UI.UpdateStepBarArrow()
    placeStrip()                                             -- the strip is as wide as the card
end

local loading = CreateFrame("Frame")
loading:RegisterEvent("PLAYER_ENTERING_WORLD")
loading:SetScript("OnEvent", function()
    shownInside = false
    if Q.db then UI.RefreshStepBar() end
end)

Q.OnChange(function() UI.RefreshStepBar() end)
