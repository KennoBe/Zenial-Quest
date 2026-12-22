local _, NS = ...
-- The step window ("thread" design): the zone, the level band and an experience bar on top; under it a thread runs
-- down the left side with one node per step. The current step is a card on the thread (verb and quest, the name of the
-- goal, distance, the target strip of UI/Targets.lua at a fixed place inside the card, the progress of the objective,
-- the other objectives of the quest), the next steps are rows on the thread, a last line counts the steps up to the next
-- level. The size is the player's (grip bottom right, saved); the number of next steps follows the height. It only reads
-- NS.Quest; the Blizzard quest tracker is not touched. The helpers for hover, click and the right-click menu
-- (UI.StepTooltip, UI.StepClick, UI.StepMenu) are shared with the path window and the map line.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local WIDTH_DEFAULT, WIDTH_MIN, WIDTH_MAX = 392, 340, 560
local HEIGHT_MIN, HEIGHT_MAX = 160, 760
local DEFAULT_ROWS, MIN_ROWS, MAX_ROWS = 4, 3, 12   -- next steps without a saved height / always / at most
local TOP_H, HEAD_H = 26, 40             -- the zone line with the buttons; the whole head with the experience bar
local ROW_H, LINE_H, EVENT_H, FOOT_H = 34, 18, 14, 18
local THREAD_X, LEFT_X, RIGHT_X = 22, 40, 14   -- the thread (centre), the text column, the right margin
local NODE_CUR, NODE_ROW = 18, 10        -- node sizes: the current step, a next step
local NODE_CUR_Y, NODE_ROW_Y = 27, 11    -- node centre under the top of the card / of a row
local STRIP_Y = 42                       -- the target strip starts here in the card, whatever the card shows
local BOTTOM, GRIP_SIZE = 14, 12         -- room under the last line: the resize grip sits in it, never on the content
local TEXT_L, TEXT_R = LEFT_X, RIGHT_X   -- card texts: left and right edge
local COUNT_W, BAR_W = 34, 48            -- objective counter and bar at the right of a line
local MAIN_COUNT_W, MAIN_H, SEG_GAP, MAX_SEGMENTS = 64, 8, 4, 10   -- main progress: counter, height, segments
local ITEM_ICON, TIME_W = 20, 48         -- use item symbol and time at the right of a next step
local MAX_OBJECTIVES, MAX_EVENTS = 6, 2
local TOP_BTNS = 124                     -- the five buttons at the right of the zone line
local MAX_PARTNERS, MENU_PARTNERS, GROUP_W = 5, 3, 110   -- names in the tooltip, in the menu; width of the mark
local GRIP = "Interface\\AddOns\\ZenialQuest\\Media\\ResizeGrip.tga"
local FADE = 0.15                    -- the only motion: the new current step fades in
local TICK = 0.25                    -- distance and arrow: a few times per second, not every frame
local SLOW_TICK = 1                    -- distances of the target rows

local bar                            -- built on the first change

local function cfg()
    local ui = Q.db.ui
    if type(ui.stepWindow) ~= "table" then ui.stepWindow = {} end
    return ui.stepWindow
end

local function colored(key, text) return "|cff" .. Th.PaletteHex(key) .. text .. "|r" end

-- Title of a next step: the verb dimmed, then the name and the count of the objective (styling only).
local function rowTitle(step)
    local verb, name = Tx.StepParts(step)
    local count = (step.need and step.need > 1) and string.format(" %d/%d", step.have or 0, step.need) or ""
    return (verb and (colored("dim", verb) .. " ") or "") .. name .. count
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

local function clock(seconds)
    seconds = math.max(0, math.floor(seconds + 0.5))
    if seconds >= 3600 then return string.format("%d:%02d h", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)) end
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function mapOf(step)
    local site = step and step.site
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
    local site, map = step and step.site, mapOf(step)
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
    local site, map = step and step.site, mapOf(step)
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
    for i, s in ipairs(Q.Steps()) do
        if s.key == step.key then
            if i > 1 then bar.offset = i - 2; UI.RefreshStepBar() end
            return
        end
    end
end

-- ------------------------------------------------------------------ frame
local function clamp(value, low, high) return math.max(low, math.min(high, value)) end

-- Saved width of the window, inside its limits.
local function windowWidth()
    local w = cfg().w
    return type(w) == "number" and clamp(w, WIDTH_MIN, WIDTH_MAX) or WIDTH_DEFAULT
end

-- Room in the card for the target strip (UI/Targets.lua, its own frame placed over this window).
local function stripHeight()
    local strip = UI.ActionStrip
    local h = type(strip) == "table" and type(strip.Height) == "function" and strip.Height()
    return type(h) == "number" and h > 0 and h or 0
end

local function placeStrip()
    local strip = UI.ActionStrip
    if type(strip) ~= "table" then return end
    if bar and not strip.attached and type(strip.Attach) == "function" then   -- once, when the window exists
        strip.headerOffset, strip.leftOffset, strip.rightOffset = HEAD_H + STRIP_Y, LEFT_X, RIGHT_X   -- fixed in the card
        strip.attached = true
        pcall(strip.Attach, bar)
    end
    if type(strip.Place) == "function" then pcall(strip.Place) end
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
    fs:SetHeight(role == "title" and 20 or (role == "body" and 16 or 14))
    fs:SetWordWrap(false); fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function put(fs, parent, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -y) end
end

-- A round node on the thread: a ring and a dot inside it. :SetY(y) puts the centre y pixels under the parent's top.
local function node(parent, size, ringKey, innerKey)
    local n = {}
    n.ring = K.Dot(parent, ringKey, size)
    n.inner = K.Dot(parent, innerKey, size - 4)
    n.inner:SetPoint("CENTER", n.ring, "CENTER", 0, 0)
    function n:SetY(y) self.ring:ClearAllPoints(); self.ring:SetPoint("CENTER", parent, "TOPLEFT", THREAD_X, -y) end
    function n:SetShown(shown) self.ring:SetShown(shown); self.inner:SetShown(shown) end
    return n
end

-- One objective line of the current card: box (with a check when done), text, bar and counter.
local function newObjective(card, i)
    local line = {}
    line.box = CreateFrame("Frame", nil, card, BackdropTemplateMixin and "BackdropTemplate" or nil)
    line.box:SetSize(12, 12)
    Th.Panel(line.box, "inset")
    line.check = K.Icon(line.box, "check", 12, "success")
    line.check:SetPoint("CENTER", line.box, "CENTER", 0, 0)
    line.text = text(card, "caption", "textSoft")
    line.bar = K.ProgressBar(card, {width = BAR_W, height = 3})
    line.count = text(card, "caption", "dim", "RIGHT")
    line.count:SetWidth(COUNT_W)
    card.lines[i] = line
    return line
end

-- The main progress of the current objective: up to ten boxes (one per item), more than that one bar, and "1 of 5".
local function newProgress(card)
    local p = {segs = {}}
    p.bar = K.ProgressBar(card, {width = 100, height = MAIN_H})
    p.count = text(card, "caption", "textSoft", "RIGHT")
    p.count:SetWidth(MAIN_COUNT_W)
    card.progress = p
    return p
end

local function newSegment(card, p, i)
    local seg = {edge = card:CreateTexture(nil, "ARTWORK"), fill = card:CreateTexture(nil, "OVERLAY")}
    seg.edge:SetHeight(MAIN_H); seg.fill:SetHeight(MAIN_H - 2)
    p.segs[i] = seg
    return seg
end

local function newRow(frame, i)
    local row = CreateFrame("Button", nil, frame)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetSize(windowWidth(), ROW_H)
    row.hover = row:CreateTexture(nil, "BACKGROUND"); row.hover:SetAllPoints()
    Th.Tint(row.hover, "SetColorTexture", "hover", .09); row.hover:Hide()
    row.sep = row:CreateTexture(nil, "ARTWORK")                  -- fine line above every row but the first
    row.sep:SetHeight(1)
    row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", LEFT_X, 0); row.sep:SetPoint("TOPRIGHT", row, "TOPRIGHT", -RIGHT_X, 0)
    Th.Tint(row.sep, "SetColorTexture", "lineSoft")
    row.node = node(row, NODE_ROW, "edge", "panel")
    row.node:SetY(NODE_ROW_Y)
    row.same = K.Dot(row, "gold", 4)                             -- same quest as the current step
    row.same:SetPoint("CENTER", row.node.ring, "CENTER", 0, 0)
    row.title = text(row, "body", "text"); put(row.title, row, LEFT_X, 3, RIGHT_X + TIME_W + ITEM_ICON + 12)
    row.time = text(row, "caption", "dim", "RIGHT"); row.time:SetWidth(TIME_W)
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -RIGHT_X, -5)
    row.item = row:CreateTexture(nil, "ARTWORK"); row.item:SetSize(ITEM_ICON, ITEM_ICON)    -- the use item, display only
    row.item:SetPoint("TOPRIGHT", row, "TOPRIGHT", -(RIGHT_X + TIME_W + 6), -3); row.item:Hide()
    row.detail = text(row, "caption", "dim"); put(row.detail, row, LEFT_X, 18, RIGHT_X)
    row.group = text(row, "caption", "accentBlue", "RIGHT"); row.group:SetWidth(GROUP_W)    -- who has the quest too
    row.group:ClearAllPoints(); row.group:SetPoint("TOPRIGHT", row, "TOPRIGHT", -RIGHT_X, -18)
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
    end
    savePosition(frame)
    UI.RefreshStepBar()
    placeStrip()
end

local function build()
    local frame = CreateFrame("Frame", "ZenialQuestStepBar", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar = frame
    frame.offset = 0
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

    -- head: zone, level and experience; the fold button in the head folds the list away (the head itself only drags)
    frame.header = CreateFrame("Button", nil, frame)
    frame.header:SetHeight(HEAD_H)
    frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0); frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    draggable(frame.header, frame)
    -- the region name itself opens the choice of zone blocks
    frame.zoneButton = CreateFrame("Button", nil, frame.header)
    frame.zoneButton:SetPoint("TOPLEFT", frame.header, "TOPLEFT", 0, 0)
    frame.zoneButton:SetPoint("TOPRIGHT", frame.header, "TOPRIGHT", -(TOP_BTNS + 90), 0)
    frame.zoneButton:SetHeight(TOP_H)
    frame.zoneButton:SetScript("OnClick", function(self) UI.ZoneMenu(self) end)
    frame.zoneButton:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) or (#Q.SectionChoices() == 0 and #Q.DungeonChoices() == 0) then return end
        tip:SetOwner(self, "ANCHOR_BOTTOMLEFT"); tip:SetText(L.chooseZone); tip:Show()
    end)
    frame.zoneButton:SetScript("OnLeave", function() if _G.GameTooltip then _G.GameTooltip:Hide() end end)
    draggable(frame.zoneButton, frame)
    frame.zone = K.Text(frame.header, "", "title", "gold")
    frame.zone:SetPoint("LEFT", frame.header, "TOPLEFT", 14, -TOP_H / 2)
    frame.zone:SetPoint("RIGHT", frame.header, "TOPRIGHT", -(TOP_BTNS + 94), -TOP_H / 2)
    frame.zone:SetHeight(20); frame.zone:SetWordWrap(false); frame.zone:SetJustifyH("LEFT")
    frame.band = K.Text(frame.header, "", "body", "textSoft")
    frame.band:SetPoint("RIGHT", frame.header, "TOPRIGHT", -(TOP_BTNS + 4), -TOP_H / 2); frame.band:SetWidth(90)
    frame.band:SetHeight(14); frame.band:SetJustifyH("RIGHT")
    -- experience: the own part of the level, the part the next steps add, and two small texts under the bar
    frame.xp = CreateFrame("Frame", nil, frame.header)
    frame.xp:SetHeight(6)
    frame.xp:SetPoint("TOPLEFT", frame.header, "TOPLEFT", 14, -(TOP_H + 2))
    frame.xp:SetPoint("TOPRIGHT", frame.header, "TOPRIGHT", -14, -(TOP_H + 2))
    frame.xp.edge = frame.xp:CreateTexture(nil, "BACKGROUND"); frame.xp.edge:SetAllPoints()
    Th.Tint(frame.xp.edge, "SetColorTexture", "line")
    frame.xp.track = frame.xp:CreateTexture(nil, "BORDER")
    frame.xp.track:SetPoint("TOPLEFT", frame.xp, "TOPLEFT", 1, -1); frame.xp.track:SetPoint("BOTTOMRIGHT", frame.xp, "BOTTOMRIGHT", -1, 1)
    Th.Tint(frame.xp.track, "SetColorTexture", "inset")
    frame.xp.fill = frame.xp:CreateTexture(nil, "ARTWORK")
    frame.xp.fill:SetPoint("TOPLEFT", frame.xp, "TOPLEFT", 1, -1); frame.xp.fill:SetPoint("BOTTOMLEFT", frame.xp, "BOTTOMLEFT", 1, 1)
    Th.Tint(frame.xp.fill, "SetColorTexture", "goldDim")
    frame.xp.gain = frame.xp:CreateTexture(nil, "ARTWORK")
    frame.xp.gain:SetPoint("TOPLEFT", frame.xp.fill, "TOPRIGHT", 0, 0); frame.xp.gain:SetPoint("BOTTOMLEFT", frame.xp.fill, "BOTTOMRIGHT", 0, 0)
    Th.Tint(frame.xp.gain, "SetColorTexture", "gold", .4)
    -- the two experience texts are kept for the tooltip of the head, not shown in the window (height)
    frame.xpLeft = text(frame.header, "caption", "dim"); put(frame.xpLeft, frame.header, 14, TOP_H + 12, 14)
    frame.xpGain = text(frame.header, "caption", "dim", "RIGHT")
    frame.xpGain:ClearAllPoints(); frame.xpGain:SetPoint("TOPRIGHT", frame.header, "TOPRIGHT", -14, -(TOP_H + 12))
    frame.xpGain:SetWidth(250)
    frame.xpLeft:SetAlpha(0); frame.xpGain:SetAlpha(0)
    -- the tooltip sits on the experience bar and the level text only: the buttons of the head line stay free
    local function xpTip(self)
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) or not frame.xp:IsShown() then return end
        tip:SetOwner(self, "ANCHOR_TOP")
        tip:AddLine(frame.band:GetText() or "", Th.PaletteColor("gold"))
        tip:AddLine(frame.xpLeft:GetText() or "", Th.PaletteColor("text"))
        local gain = frame.xpGain:GetText()
        if gain and gain ~= "" then tip:AddLine(gain, Th.PaletteColor("textSoft")) end
        tip:Show()
    end
    local function hideTip() if _G.GameTooltip then _G.GameTooltip:Hide() end end
    frame.xpHover = CreateFrame("Button", nil, frame.header)              -- the bar line, a little taller than the bar
    frame.xpHover:SetPoint("TOPLEFT", frame.header, "TOPLEFT", 0, -(TOP_H - 2))
    frame.xpHover:SetPoint("BOTTOMRIGHT", frame.header, "BOTTOMRIGHT", 0, 0)
    frame.bandHover = CreateFrame("Button", nil, frame.header)            -- the level text left of the buttons
    frame.bandHover:SetPoint("TOPRIGHT", frame.header, "TOPRIGHT", -(TOP_BTNS + 4), 0)
    frame.bandHover:SetSize(90, TOP_H)
    for _, hover in ipairs({frame.xpHover, frame.bandHover}) do
        hover:SetScript("OnEnter", xpTip); hover:SetScript("OnLeave", hideTip)
        hover:SetScript("OnClick", function() frame.header:Click() end)
        draggable(hover, frame)
    end
    frame.headLine = frame:CreateTexture(nil, "ARTWORK")        -- under the head
    frame.headLine:SetHeight(1)
    frame.headLine:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -HEAD_H); frame.headLine:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -HEAD_H)
    Th.Tint(frame.headLine, "SetColorTexture", "line")

    frame.waypoint = K.IconButton(frame, "pin", 22, function() UI.StepWaypoint(Q.Current()) end, L.waypoint)
    frame.skip = K.IconButton(frame, "chevronRight", 22, function()
        local step = Q.Current()
        if step then Q.SkipStep(step.key) end
    end, L.skipStep)
    frame.path = K.IconButton(frame, "quests", 22, function() UI.TogglePath() end, L.openPath)
    frame.close = K.IconButton(frame, "close", 22, function() UI.CloseStepBar() end, L.hideStepBar)
    frame.fold = K.IconButton(frame, "chevronDown", 22, function() UI.ToggleFold() end, L.foldSteps)
    frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -4)
    frame.fold:SetPoint("RIGHT", frame.close, "LEFT", -2, 0)
    frame.path:SetPoint("RIGHT", frame.fold, "LEFT", -2, 0)
    frame.skip:SetPoint("RIGHT", frame.path, "LEFT", -2, 0)
    frame.waypoint:SetPoint("RIGHT", frame.skip, "LEFT", -2, 0)
    -- the head buttons lie above the head (same parent level otherwise: the head could take their clicks)
    local headLevel = frame.header.GetFrameLevel and frame.header:GetFrameLevel() or 1
    for _, b in ipairs({frame.waypoint, frame.skip, frame.path, frame.fold, frame.close}) do
        if b.SetFrameLevel then b:SetFrameLevel(headLevel + 3) end
    end

    -- the thread: one line through the whole list
    frame.thread = frame:CreateTexture(nil, "ARTWORK")
    frame.thread:SetWidth(2)
    Th.Tint(frame.thread, "SetColorTexture", "line")
    frame.thread:Hide()

    -- the current step: a container for the clicks and the fade, its node on the thread, and the card inside it
    local cur = CreateFrame("Button", nil, frame)
    frame.current = cur
    cur.lines, cur.events = {}, {}
    cur:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -HEAD_H); cur:SetWidth(windowWidth()); cur:SetHeight(40)
    draggable(cur, frame)
    cur:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
    cur:SetScript("OnEnter", function(self) if self.step then UI.StepTooltip(self, self.step) end end)
    cur:SetScript("OnLeave", UI.HideTooltip)
    frame.status = text(cur, "body", "textSoft"); put(frame.status, cur, 14, 8, 10)
    frame.status:Hide()
    cur.node = node(cur, NODE_CUR, "goldDim", "gold")
    cur.node:SetY(NODE_CUR_Y)

    local card = CreateFrame("Frame", nil, cur)
    cur.card = card
    card.lines, card.events = cur.lines, cur.events
    card:SetPoint("TOPLEFT", cur, "TOPLEFT", 0, 0); card:SetPoint("TOPRIGHT", cur, "TOPRIGHT", 0, 0)
    card:SetHeight(60)
    card.sep = card:CreateTexture(nil, "ARTWORK")               -- under the card
    card.sep:SetHeight(1)
    card.sep:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", LEFT_X, 0); card.sep:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -RIGHT_X, 0)
    Th.Tint(card.sep, "SetColorTexture", "line")
    frame.lead = text(card, "caption", "goldDim"); put(frame.lead, card, LEFT_X, 5, 100)
    frame.group = text(card, "caption", "accentBlue", "RIGHT"); frame.group:SetWidth(GROUP_W)
    frame.group:ClearAllPoints(); frame.group:SetPoint("TOPRIGHT", card, "TOPRIGHT", -RIGHT_X, -5)
    frame.title = text(card, "title", "goldText"); put(frame.title, card, LEFT_X, 18, 100)
    frame.arrow = K.Icon(card, "chevronRight", 18, "gold")
    frame.arrow:SetPoint("TOPRIGHT", card, "TOPRIGHT", -(RIGHT_X + 58), -20)
    frame.distance = text(card, "heading", "goldBright", "RIGHT"); frame.distance:SetWidth(56)
    frame.distance:ClearAllPoints(); frame.distance:SetPoint("TOPRIGHT", card, "TOPRIGHT", -RIGHT_X, -22)
    frame.where = text(card, "caption", "textSoft"); put(frame.where, card, LEFT_X, STRIP_Y, RIGHT_X)

    -- the next steps (rows are made when the height has room for them), and the line under them
    frame.rows = {}
    frame.foot = text(frame, "caption", "muted")

    -- grip bottom right: drag to change the size (not in combat: the action strip cannot follow)
    local grip = CreateFrame("Button", nil, frame)
    frame.grip = grip
    grip:SetSize(GRIP_SIZE, GRIP_SIZE)
    grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    if frame.GetFrameLevel and grip.SetFrameLevel then grip:SetFrameLevel(frame:GetFrameLevel() + 10) end
    grip.tex = grip:CreateTexture(nil, "OVERLAY"); grip.tex:SetAllPoints()
    grip.tex:SetTexture(GRIP)
    Th.Tint(grip.tex, "SetVertexColor", "goldDim")
    grip:SetScript("OnEnter", function(self) Th.Tint(self.tex, "SetVertexColor", "gold") end)
    grip:SetScript("OnLeave", function(self) Th.Tint(self.tex, "SetVertexColor", "goldDim") end)
    grip:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" or A.Combat() then return end
        frame.sizing = true
        frame:StartSizing("BOTTOMRIGHT")
    end)
    grip:SetScript("OnMouseUp", function() finishSizing(frame) end)

    -- experience: the bar follows the game's events, the layout is not touched
    frame.events = CreateFrame("Frame")
    for _, name in ipairs({"PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP"}) do pcall(frame.events.RegisterEvent, frame.events, name) end
    frame.events:SetScript("OnEvent", function() UI.UpdateStepBarXp() end)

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
            local strip = UI.ActionStrip
            if type(strip) == "table" and type(strip.UpdateDistances) == "function" then pcall(strip.UpdateDistances) end
        end
    end)
    placeStrip()                                             -- the window is complete: the strip attaches to it
    return frame
end

-- Distance and arrow of the current step.
function UI.UpdateStepBarArrow()
    if not bar or not bar:IsShown() then return end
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
-- The bar and its texts: the part of the level the character has, the part the next steps add (the level at the end of
-- the third step, at most the end of this level), what is missing, and what the next steps bring in percent. Also the
-- level band of the head. Own frames and texts only; the events call it without a new layout.
function UI.UpdateStepBarXp()
    local frame = bar
    if not (frame and frame.xp) then return end
    local p = A.Player()
    local shown = frame.step ~= nil and p.xpMax > 0
    frame.xp:SetShown(shown); frame.xpLeft:SetShown(shown); frame.xpGain:SetShown(shown)
    if not shown then
        frame.band:SetText("")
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
    local inner = math.max(0, (frame:GetWidth() or windowWidth()) - 28 - 2)
    local fill = math.floor(inner * own + 0.5)
    local add = math.min(math.floor(inner * gain + 0.5), math.max(0, inner - fill))
    frame.xp.fill:SetWidth(math.max(0.001, fill)); frame.xp.fill:SetShown(fill > 0)
    frame.xp.gain:SetWidth(math.max(0.001, add)); frame.xp.gain:SetShown(add > 0)
    frame.xpLeft:SetText(string.format(L.xpLeft, thousands(math.max(0, p.xpMax - p.xp))))
    local percent = math.floor(gain * 100 + 0.5)
    local gainText = ""
    if percent > 0 then
        gainText = counted == 1 and string.format(L.xpGainOne, percent) or string.format(L.xpGainMany, counted, percent)
    end
    frame.xpGain:SetText(gainText)
    frame.band:SetText(string.format(L.levelBand, p.level, p.level + 1))
end

-- ------------------------------------------------------------------ content
local function zoneName(data, zone)
    local map = A.MapOfZone(data, zone)
    local name = map and A.MapName(map)
    if name then return name end
    local rec = data and data.zones and data.zones[zone]
    if not rec then return nil end
    return NS.Text(rec.de ~= nil and rec.de ~= "" and rec.de or rec.n, rec.n)
end

-- Zones of the current route section (the first zone with a site as fallback), at most two, separated by a comma.
local function headerZones(step)
    local data, route = Q.Data(), Q.route
    local section = route and route.section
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
        local name = zoneName(data, z)
        if name and not seen[name] and #names < 2 then seen[name] = true; names[#names + 1] = name end
    end
    return table.concat(names, ", ")
end

-- Where a step is: the detail (person or quest) and the zone, separated by a comma; a travel step names its zone itself.
local function whereText(step)
    local detail = Tx.StepDetail(step)
    local zone = step.site and step.site.zone and Tx.ZoneName(step.site.zone)
    if zone and detail and detail:find(zone, 1, true) then zone = nil end
    if detail and zone then return detail .. ", " .. zone end
    return detail or zone
end

-- Second line of a next step: the detail, with the zone when it is another one than the current step's.
local function rowDetail(next, step)
    local detail = Tx.StepDetail(next)
    local zone = next.site and next.site.zone
    if zone and not (step.site and step.site.zone == zone) then
        local name = Tx.ZoneName(zone)
        if name and not (detail and detail:find(name, 1, true)) then
            detail = detail and (detail .. ", " .. name) or name
        end
    end
    return detail or ""
end

-- Every objective of the quest of a step: the game's own lines when the quest is in the log (also the finished ones),
-- else what the data says the quest will ask for (preview, true as second value).
local function goalsOf(step)
    local qid = step.quest
    if not qid then return {}, false end
    local live = (step.kind ~= "A" or A.InLog(qid)) and A.QuestObjectives(qid) or {}
    if #live > 0 then return live, false end
    if step.kind ~= "T" then return Tx.QuestGoals(qid), true end
    return {}, false
end

local function hideLines(cur, firstObjective, firstEvent)
    for i = firstObjective, #cur.lines do
        local line = cur.lines[i]
        line.box:Hide(); line.text:Hide(); line.bar:Hide(); line.count:Hide()
    end
    for i = firstEvent, #cur.events do cur.events[i]:Hide() end
end

local function hideProgress(card)
    local p = card.progress
    if not p then return end
    p.bar:Hide(); p.count:Hide()
    for _, seg in ipairs(p.segs) do seg.edge:Hide(); seg.fill:Hide() end
end

-- The progress of the objective the step is about: boxes for up to ten, a bar above that, "1 of 5" on the right.
local function fillProgress(card, y, width, o)
    local p = card.progress or newProgress(card)
    local have = o.finished and o.need or math.min(o.done or 0, o.need)
    local total = width - LEFT_X - RIGHT_X - MAIN_COUNT_W - 8
    p.count:ClearAllPoints(); p.count:SetPoint("TOPRIGHT", card, "TOPRIGHT", -RIGHT_X, -(y - 3))
    p.count:SetText(string.format(L.countOf, have, o.need)); p.count:Show()
    if o.need <= MAX_SEGMENTS then
        p.bar:Hide()
        local each = math.floor((total - (o.need - 1) * SEG_GAP) / o.need)
        for i = 1, MAX_SEGMENTS do
            local seg = p.segs[i] or (i <= o.need and newSegment(card, p, i)) or nil
            if seg then
                if i <= o.need then
                    local x = LEFT_X + (i - 1) * (each + SEG_GAP)
                    local done = i <= have
                    seg.edge:SetWidth(each); seg.fill:SetWidth(math.max(1, each - 2))
                    seg.edge:ClearAllPoints(); seg.edge:SetPoint("TOPLEFT", card, "TOPLEFT", x, -y)
                    seg.fill:ClearAllPoints(); seg.fill:SetPoint("TOPLEFT", card, "TOPLEFT", x + 1, -(y + 1))
                    Th.Tint(seg.edge, "SetColorTexture", done and "gold" or "fieldEdge")
                    Th.Tint(seg.fill, "SetColorTexture", done and "gold" or "inset")
                    seg.edge:Show(); seg.fill:Show()
                else
                    seg.edge:Hide(); seg.fill:Hide()
                end
            end
        end
    else
        for _, seg in ipairs(p.segs) do seg.edge:Hide(); seg.fill:Hide() end
        p.bar:ClearAllPoints(); p.bar:SetPoint("TOPLEFT", card, "TOPLEFT", LEFT_X, -y)
        p.bar:SetBarWidth(total); p.bar:SetValue(have, o.need); p.bar:SetTone("gold"); p.bar:Show()
    end
end

-- One objective line: box, text, and for a counted objective the bar and "3/10" on the right.
local function fillGoal(card, i, y, o, state)
    local line = card.lines[i] or newObjective(card, i)
    local done = o.finished == true
    line.box:ClearAllPoints(); line.box:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_L, -(y + 1)); line.box:Show()
    line.check:SetShown(done)
    Th.Tint(line.box, "SetBackdropBorderColor", done and "success" or "goldDim")
    -- the game's line ends in "3/10"; the count is shown beside the bar instead
    line.text:SetText((o.text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")))
    Th.Tint(line.text, "SetTextColor", (done or state == "preview") and "dim" or "textSoft")
    local counted = o.need > 0
    put(line.text, card, TEXT_L + 18, y, counted and (TEXT_R + COUNT_W + BAR_W + 12) or TEXT_R)
    line.text:Show()
    if counted then
        local have = done and o.need or o.done
        line.bar:ClearAllPoints(); line.bar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -(TEXT_R + COUNT_W + 6), -(y + 5))
        line.bar:SetValue(have, o.need); line.bar:SetTone(done and "success" or (state == "preview" and "dim" or "gold")); line.bar:Show()
        line.count:ClearAllPoints(); line.count:SetPoint("TOPRIGHT", card, "TOPRIGHT", -TEXT_R, -(y + 1))
        line.count:SetText(have .. "/" .. o.need)
        Th.Tint(line.count, "SetTextColor", done and "success" or "dim")
        line.count:Show()
    else
        line.bar:Hide(); line.count:Hide()
    end
end

-- Fills the card: verb and name, the room of the target strip (it hangs at STRIP_Y whatever follows), where, the
-- progress, the other objectives of the quest, the events before the step. Returns the card height.
local function fillCard(card, step, width)
    local frame = bar
    local verb, name = Tx.StepParts(step)
    frame.lead:SetText(Tx.StepLead(step, verb)); frame.title:SetText(name)
    local with = NS.Group.Short(step.quest)
    frame.group:SetText(with or ""); frame.group:SetShown(with ~= nil)
    put(frame.lead, card, LEFT_X, 5, with and (RIGHT_X + GROUP_W + 6) or 100)
    local y = STRIP_Y
    local room = stripHeight()
    if room > 0 then y = y + room + 6 end
    local where = step.kind ~= "O" and whereText(step) or nil     -- an objective names its quest in the small line
    frame.where:SetText(where or ""); frame.where:SetShown(where ~= nil)
    if where then put(frame.where, card, LEFT_X, y, RIGHT_X); y = y + LINE_H end
    local goals, preview = goalsOf(step)
    if step.kind == "T" and #goals > 0 then
        local all = true
        for _, o in ipairs(goals) do if not o.finished then all = false end end
        if all then goals = {{text = L.allGoalsDone, done = 0, need = 0, finished = true}} end
    end
    local own, ownAt                                         -- the objective the step is about
    if step.kind == "O" and step.obj then
        for i, o in ipairs(goals) do
            if (o.index or i) == step.obj then own, ownAt = o, i; break end
        end
    end
    if own and own.need > 0 and not preview then
        fillProgress(card, y + 2, width, own)
        y = y + 2 + MAIN_H + 6
    else
        hideProgress(card)
    end
    local shown = 0
    for i, o in ipairs(goals) do
        if shown >= MAX_OBJECTIVES then break end
        if i ~= ownAt then
            shown = shown + 1
            fillGoal(card, shown, y, o, preview and "preview" or "open")
            y = y + LINE_H
        end
    end
    local events = 0
    for _, ev in ipairs(step.before or {}) do
        local line = Tx.EventText(ev)
        if line and events < MAX_EVENTS then
            events = events + 1
            local fs = card.events[events]
            if not fs then fs = text(card, "caption", "dim"); card.events[events] = fs end
            fs:SetText(line)
            put(fs, card, TEXT_L, y + (events == 1 and 2 or 0), TEXT_R); fs:Show()
            y = y + EVENT_H + (events == 1 and 2 or 0)
        end
    end
    hideLines(card, shown + 1, events + 1)
    return y + 6
end

local function showStatus(frame, message)
    frame.step, frame.currentKey = nil, nil
    local cur = frame.current
    cur.step = nil
    frame.zone:SetText(L.title); frame.band:SetText("")
    cur.card:Hide(); cur.node:SetShown(false)
    frame.status:SetText(message); frame.status:Show()
    hideLines(cur, 1, 1)
    for _, row in ipairs(frame.rows) do row:Hide() end
    frame.thread:Hide(); frame.foot:Hide()
    frame.waypoint:Hide(); frame.skip:Hide()
    UI.UpdateStepBarXp()
    cur:SetWidth(frame.sizing and frame:GetWidth() or windowWidth())
    cur:SetHeight(32)
    if not frame.sizing then frame:SetHeight(HEAD_H + 32 + BOTTOM) end
end

-- "7 more steps to level 8, about 31 minutes": the steps after the last shown one up to the first that reaches the next
-- full level; nil when there is none or the times are unknown.
local function footText(steps, last)
    local level
    for i = last, 1, -1 do
        if steps[i] and steps[i].level then level = steps[i].level; break end
    end
    if not level then return nil end
    local target = math.floor(level) + 1
    for j = last + 1, #steps do
        local lv = steps[j].level
        if lv and lv >= target then
            local a, b = steps[last] and steps[last].at, steps[j].at
            if not (a and b) then return nil end
            local minutes = math.floor((b - a) / 60 + 0.5)
            local when = minutes >= 2 and string.format(L.aboutMinutes, minutes) or L.aboutMinute
            return string.format(j - last == 1 and L.moreStepsOne or L.moreStepsMany, j - last, target, when)
        end
    end
    return nil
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
    if UI.ActionStrip and UI.ActionStrip.Refresh then pcall(UI.ActionStrip.Refresh) end
end

-- The X of the window: in an instance it only ends the wish to see it there, the setting stays.
-- Folds the next steps away or shows them again (saved per account).
function UI.ToggleFold()
    cfg().collapsed = not cfg().collapsed or nil
    UI.RefreshStepBar()
end

function UI.CloseStepBar()
    if not Q.db then return end
    if not outOfPlace() then return UI.SetStepBarShown(false) end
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

function UI.RefreshStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown == false or hiddenByInstance() then
        if bar then bar:Hide() end
        return
    end
    local frame = bar or build()
    frame:Show()
    frame.laying = true                                      -- own size changes must not start another layout
    Th.Tint(frame, "SetBackdropColor", "panel", cfg().alpha or 0.92)
    if not frame.sizing then frame:SetWidth(windowWidth()) end
    local width = frame:GetWidth()
    local key = STATUS_TEXT[Q.status]
    if key then
        showStatus(frame, L[key])
        frame.laying = nil
        return
    end
    local step = Q.Current()
    if not step then
        showStatus(frame, L.done)
        frame.laying = nil
        return
    end

    local cur = frame.current
    if frame.currentKey ~= step.key then
        frame.currentKey = step.key
        frame.offset = 0
        if not A.Combat() then Th.Reveal(cur, 0, FADE) end
    end
    frame.step, cur.step = step, step
    frame.waypoint:SetShown(step.site ~= nil); frame.skip:Show()

    frame.zone:SetText(headerZones(step))
    UI.UpdateStepBarXp()

    frame.status:Hide(); cur.card:Show(); cur.node:SetShown(true)
    cur.card:SetHeight(fillCard(cur.card, step, width))
    local blockHeight = cur.card:GetHeight()
    cur:SetWidth(width); cur:SetHeight(blockHeight)

    -- the next steps: as many rows as the height has room for (4 until the player has sized the window)
    local steps = Q.Steps()
    local total = #steps
    local collapsed = cfg().collapsed == true
    -- the fold button: open list = arrow down, folded = arrow right (as the sections of the path window)
    Th.SetIcon(frame.fold.icon, collapsed and "chevronRight" or "chevronDown", "textSoft")
    frame.fold.zenialTooltip = collapsed and L.unfoldSteps or L.foldSteps
    local top = HEAD_H + blockHeight
    local maxHeight = frame.sizing and frame:GetHeight() or cfg().h
    local fit = DEFAULT_ROWS
    if type(maxHeight) == "number" then
        fit = clamp(math.floor((maxHeight - top - FOOT_H - BOTTOM) / ROW_H), MIN_ROWS, MAX_ROWS)
    end
    local offset = math.max(0, math.min(frame.offset or 0, total - 1 - math.max(1, fit)))
    frame.offset = offset
    local count = collapsed and 0 or math.max(0, math.min(fit, total - 1 - offset))
    for i = #frame.rows + 1, count do newRow(frame, i) end
    local strip = UI.ActionStrip
    local itemOf = type(strip) == "table" and type(strip.QuestItemIcon) == "function" and strip.QuestItemIcon or nil
    for i, row in ipairs(frame.rows) do
        local index = 1 + offset + i
        local next = i <= count and steps[index] or nil
        row.step = next
        if next then
            row:ClearAllPoints(); row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(top + (i - 1) * ROW_H))
            row:SetWidth(width)
            row.title:SetText(rowTitle(next))
            row.time:SetText((next.at and step.at) and clock(next.at - step.at) or "")
            row.detail:SetText(rowDetail(next, step))
            local with = NS.Group.Short(next.quest)
            row.group:SetText(with or ""); row.group:SetShown(with ~= nil)
            put(row.detail, row, LEFT_X, 18, with and (RIGHT_X + GROUP_W + 6) or RIGHT_X)
            row.same:SetShown(next.quest ~= nil and next.quest == step.quest)
            row.sep:SetShown(i > 1)
            local icon = itemOf and next.kind == "O" and next.task and next.task.unit == "use" and itemOf(next.quest) or nil
            if icon then row.item:SetTexture(icon); row.item:Show() else row.item:Hide() end
            row:Show()
        else
            row:Hide()
        end
    end
    -- the thread runs from the current step's node to the last shown step's node
    if count > 0 then
        local from, to = HEAD_H + NODE_CUR_Y, top + (count - 1) * ROW_H + NODE_ROW_Y
        frame.thread:ClearAllPoints()
        frame.thread:SetPoint("TOPLEFT", frame, "TOPLEFT", THREAD_X - 1, -from)
        frame.thread:SetHeight(to - from)
        frame.thread:Show()
    else
        frame.thread:Hide()
    end
    local foot = count > 0 and footText(steps, offset + 1 + count) or nil
    frame.foot:SetText(foot or "")
    frame.foot:SetShown(foot ~= nil)
    if foot then put(frame.foot, frame, LEFT_X, top + count * ROW_H + 2, RIGHT_X + GRIP_SIZE) end
    if not frame.sizing then
        frame:SetHeight(top + count * ROW_H + (foot and FOOT_H or 0) + BOTTOM)
    end
    frame.laying = nil
    UI.UpdateStepBarArrow()
    if frame.placedWidth ~= width then frame.placedWidth = width; placeStrip() end   -- the strip is as wide as the card
end

local loading = CreateFrame("Frame")
loading:RegisterEvent("PLAYER_ENTERING_WORLD")
loading:SetScript("OnEvent", function()
    shownInside = false
    if Q.db then UI.RefreshStepBar() end
end)

Q.OnChange(function() UI.RefreshStepBar() end)
