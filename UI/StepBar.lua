local _, NS = ...
-- The step window: zone and level band on top, the current step as a card (where it is, every objective of the quest
-- with its state), then the next steps as separated rows. The size is the player's (grip bottom right, saved); the
-- number of next steps follows the height. It only reads NS.Quest; the Blizzard quest tracker is not touched. The
-- helpers for hover, click and the right-click menu (UI.StepTooltip, UI.StepClick, UI.StepMenu) are shared with the
-- path window and the map line.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local WIDTH_DEFAULT, WIDTH_MIN, WIDTH_MAX = 330, 280, 520
local HEIGHT_MIN, HEIGHT_MAX = 160, 700
local DEFAULT_ROWS, MAX_ROWS = 4, 12     -- next steps without a saved height / at most
local HEADER_H, ROW_H, LINE_H, EVENT_H = 28, 36, 18, 14
local CARD_X, CARD_Y = 8, 4              -- margin of the current-step card inside the window
local BOTTOM, GRIP_SIZE = 14, 12         -- room under the last line: the resize grip sits in it, never on the content
local TEXT_L, TEXT_R = 13, 10            -- card texts: left (border, stripe, padding) and right edge
local COUNT_W, BAR_W = 34, 48            -- objective counter and bar at the right of a line
local MAX_OBJECTIVES, MAX_EVENTS = 6, 2
local GRIP = "Interface\\AddOns\\ZenialQuest\\Media\\ResizeGrip.tga"
local FADE = 0.15                    -- the only motion: the new current step fades in
local TICK = 0.25                    -- distance and arrow: a few times per second, not every frame

local bar                            -- built on the first change

local function cfg()
    local ui = Q.db.ui
    if type(ui.stepWindow) ~= "table" then ui.stepWindow = {} end
    return ui.stepWindow
end

local function colored(key, text) return "|cff" .. Th.PaletteHex(key) .. text .. "|r" end

-- Verb as it is, the name after the first colon in blue (styling only, nothing depends on the text).
local function titleText(step)
    local title = Tx.StepTitle(step)
    local head, rest = string.match(title, "^(.-: )(.+)$")
    if not head then return title end
    return head .. colored("accentBlue", rest)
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

-- Right click: waypoint, leave out the step, leave out the quest.
function UI.StepMenu(owner, step)
    local menu = _G.MenuUtil
    if not step or type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    pcall(menu.CreateContextMenu, owner, function(_, root)
        root:CreateButton(L.setWaypoint, function() UI.StepWaypoint(step) end)
        root:CreateButton(L.skipStep, function() Q.SkipStep(step.key) end)
        if step.quest then root:CreateButton(L.skipQuest, function() Q.SkipQuest(step.quest) end) end
    end)
end

-- Click on the region name: automatic or one of the zone blocks that fit the level now.
function UI.ZoneMenu(owner)
    local menu = _G.MenuUtil
    if type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    local choices = Q.SectionChoices()
    if #choices == 0 then return end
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

-- Room under the header for the action strip (UI/Targets.lua, its own frame placed over this window).
local function stripHeight()
    local strip = UI.ActionStrip
    local h = type(strip) == "table" and type(strip.Height) == "function" and strip.Height()
    return type(h) == "number" and h > 0 and h or 0
end

local function placeStrip()
    local strip = UI.ActionStrip
    if type(strip) ~= "table" then return end
    if bar and not strip.attached and type(strip.Attach) == "function" then   -- once, when the window exists
        strip.headerOffset = HEADER_H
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
    fs:SetHeight(role == "body" and 16 or 14)
    fs:SetWordWrap(false); fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function put(fs, parent, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -right, -y) end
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

local function newRow(frame, i)
    local row = CreateFrame("Button", nil, frame)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetSize(windowWidth(), ROW_H)
    row.hover = row:CreateTexture(nil, "BACKGROUND"); row.hover:SetAllPoints()
    Th.Tint(row.hover, "SetColorTexture", "hover", .09); row.hover:Hide()
    row.sep = row:CreateTexture(nil, "ARTWORK")                  -- fine line above every row
    row.sep:SetHeight(1)
    row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", 12, 0); row.sep:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, 0)
    Th.Tint(row.sep, "SetColorTexture", "goldDim", .25)
    row.same = K.Dot(row, "gold", 6)                             -- same quest as the current step
    row.same:SetPoint("CENTER", row, "TOPLEFT", 9, -12)
    row.num = text(row, "body", "dim"); put(row.num, row, 16, 4); row.num:SetWidth(18)
    row.title = text(row, "body", "textSoft"); put(row.title, row, 36, 4, 66)
    row.time = text(row, "caption", "dim", "RIGHT"); row.time:SetWidth(48)
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10, -6)
    row.detail = text(row, "caption", "dim"); put(row.detail, row, 36, 20, 10)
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
    placeStrip()
    frame:SetScript("OnMouseWheel", function(self, delta)
        if cfg().collapsed then return end
        self.offset = (self.offset or 0) - delta             -- wheel up: earlier steps
        UI.RefreshStepBar()
    end)
    frame:SetScript("OnSizeChanged", function(self)          -- while the grip is held the layout follows the size
        if self.sizing and not self.laying then UI.RefreshStepBar() end
    end)

    -- header: zone and level band; a click folds the list away
    frame.header = CreateFrame("Button", nil, frame)
    frame.header:SetHeight(HEADER_H)
    frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0); frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -100, 0)
    frame.header:SetScript("OnClick", function()
        cfg().collapsed = not cfg().collapsed or nil
        UI.RefreshStepBar()
    end)
    draggable(frame.header, frame)
    -- the region name itself opens the choice of zone blocks
    frame.zoneButton = CreateFrame("Button", nil, frame.header)
    frame.zoneButton:SetPoint("TOPLEFT", frame.header, "TOPLEFT", 0, 0)
    frame.zoneButton:SetPoint("BOTTOMRIGHT", frame.header, "BOTTOMRIGHT", -50, 0)
    frame.zoneButton:SetScript("OnClick", function(self) UI.ZoneMenu(self) end)
    frame.zoneButton:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) or #Q.SectionChoices() == 0 then return end
        tip:SetOwner(self, "ANCHOR_BOTTOMLEFT"); tip:SetText(L.chooseZone); tip:Show()
    end)
    frame.zoneButton:SetScript("OnLeave", function() if _G.GameTooltip then _G.GameTooltip:Hide() end end)
    draggable(frame.zoneButton, frame)
    frame.zone = K.Text(frame.header, "", "heading", "text")
    frame.zone:SetPoint("LEFT", frame.header, "LEFT", 12, 0); frame.zone:SetPoint("RIGHT", frame.header, "RIGHT", -50, 0)
    frame.zone:SetHeight(16); frame.zone:SetWordWrap(false); frame.zone:SetJustifyH("LEFT")
    frame.band = K.Text(frame.header, "", "caption", "dim")
    frame.band:SetPoint("RIGHT", frame.header, "RIGHT", -4, 0); frame.band:SetWidth(46)
    frame.band:SetHeight(14); frame.band:SetJustifyH("RIGHT")

    frame.waypoint = K.IconButton(frame, "pin", 22, function() UI.StepWaypoint(Q.Current()) end, L.waypoint)
    frame.skip = K.IconButton(frame, "chevronRight", 22, function()
        local step = Q.Current()
        if step then Q.SkipStep(step.key) end
    end, L.skipStep)
    frame.path = K.IconButton(frame, "quests", 22, function() UI.TogglePath() end, L.openPath)
    frame.close = K.IconButton(frame, "close", 22, function() UI.SetStepBarShown(false) end, L.hideStepBar)
    frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -3)
    frame.path:SetPoint("RIGHT", frame.close, "LEFT", -2, 0)
    frame.skip:SetPoint("RIGHT", frame.path, "LEFT", -2, 0)
    frame.waypoint:SetPoint("RIGHT", frame.skip, "LEFT", -2, 0)

    -- the current step: a container for the clicks and the fade, and the card inside it
    local cur = CreateFrame("Button", nil, frame)
    frame.current = cur
    cur.lines, cur.events = {}, {}
    cur:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -HEADER_H); cur.headY = HEADER_H; cur:SetWidth(windowWidth()); cur:SetHeight(40)
    draggable(cur, frame)
    cur:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
    cur:SetScript("OnEnter", function(self) if self.step then UI.StepTooltip(self, self.step) end end)
    cur:SetScript("OnLeave", UI.HideTooltip)
    frame.status = text(cur, "body", "textSoft"); put(frame.status, cur, 12, 2, 10)
    frame.status:Hide()

    local card = CreateFrame("Frame", nil, cur, BackdropTemplateMixin and "BackdropTemplate" or nil)
    cur.card = card
    card.lines, card.events = cur.lines, cur.events
    card:SetPoint("TOPLEFT", cur, "TOPLEFT", CARD_X, -CARD_Y); card:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -CARD_X, -CARD_Y)
    card:SetHeight(60)
    Th.Panel(card, "inset")
    card.stripe = card:CreateTexture(nil, "ARTWORK")             -- the gold accent on the left edge
    card.stripe:SetWidth(2)
    card.stripe:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1); card.stripe:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 1, 1)
    Th.Tint(card.stripe, "SetColorTexture", "gold")
    frame.title = text(card, "body", "text"); put(frame.title, card, TEXT_L, 8, 86)
    frame.arrow = K.Icon(card, "chevronRight", 16, "gold")
    frame.arrow:SetPoint("TOPRIGHT", card, "TOPRIGHT", -66, -8)
    frame.distance = text(card, "caption", "textSoft", "RIGHT"); frame.distance:SetWidth(52)
    frame.distance:ClearAllPoints(); frame.distance:SetPoint("TOPRIGHT", card, "TOPRIGHT", -TEXT_R, -10)
    frame.where = text(card, "caption", "textSoft"); put(frame.where, card, TEXT_L, 26, TEXT_R)

    -- the next steps (rows are made when the height has room for them)
    frame.rows = {}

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

    local since = 0
    frame:SetScript("OnUpdate", function(self, elapsed)
        if self.moving then placeStrip() end                 -- the action strip follows the window while it is dragged
        since = since + elapsed
        if since < TICK then return end
        since = 0
        UI.UpdateStepBarArrow()
    end)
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

-- ------------------------------------------------------------------ content
local function zoneName(data, zone)
    local map = A.MapOfZone(data, zone)
    local name = map and A.MapName(map)
    if name then return name end
    local rec = data and data.zones and data.zones[zone]
    if not rec then return nil end
    return NS.Text(rec.de ~= nil and rec.de ~= "" and rec.de or rec.n, rec.n)
end

-- Zones of the current route section and its level band (the player's level up to the end of the route as fallback).
local function headerTexts(step)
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
    local band = ""
    local from, to
    if section and section.from and section.to then
        from, to = math.floor(section.from), math.ceil(section.to)
    elseif route and route.endLevel then
        from, to = A.Player().level, math.floor(route.endLevel)
    end
    if from and to then band = from == to and tostring(from) or (from .. "–" .. to) end
    return table.concat(names, ", "), band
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

-- One objective line: box, text, and for a counted objective the bar and "3/10" on the right.
local function fillGoal(card, i, y, o, state)
    local line = card.lines[i] or newObjective(card, i)
    local done = o.finished == true
    line.box:ClearAllPoints(); line.box:SetPoint("TOPLEFT", card, "TOPLEFT", TEXT_L, -(y + 1)); line.box:Show()
    line.check:SetShown(done)
    Th.Tint(line.box, "SetBackdropBorderColor", done and "success" or "goldDim")
    -- the game's line ends in "3/10"; the count is shown beside the bar instead
    line.text:SetText((o.text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")))
    Th.Tint(line.text, "SetTextColor", (done or state == "preview") and "dim" or (state == "own" and "text" or "textSoft"))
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

-- Fills the card: where, every objective of the quest, the events before the step. Returns the card height.
local function fillCard(card, step)
    local frame = bar
    local where = whereText(step)
    frame.where:SetText(where or ""); frame.where:SetShown(where ~= nil)
    local y = where and 46 or 28
    local goals, preview = goalsOf(step)
    local shown = 0
    if step.kind == "T" and #goals > 0 then
        local all = true
        for _, o in ipairs(goals) do if not o.finished then all = false end end
        if all then goals = {{text = L.allGoalsDone, done = 0, need = 0, finished = true}} end
    end
    for i, o in ipairs(goals) do
        if i > MAX_OBJECTIVES then break end
        local state = preview and "preview" or ((step.kind == "O" and step.obj == i) and "own" or "open")
        fillGoal(card, i, y, o, state)
        shown, y = i, y + LINE_H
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
    return y + 8
end

-- Top of the current step: the header and the room for the action strip. Only own frames move.
local function headOf(frame)
    local head = HEADER_H + stripHeight()
    local cur = frame.current
    if cur.headY ~= head then
        cur.headY = head
        cur:ClearAllPoints(); cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -head)
    end
    return head
end

local function showStatus(frame, message)
    frame.step, frame.currentKey = nil, nil
    local cur = frame.current
    cur.step = nil
    frame.zone:SetText(L.title); frame.band:SetText("")
    cur.card:Hide()
    frame.status:SetText(message); frame.status:Show()
    hideLines(cur, 1, 1)
    for _, row in ipairs(frame.rows) do row:Hide() end
    frame.waypoint:Hide(); frame.skip:Hide()
    cur:SetWidth(frame.sizing and frame:GetWidth() or windowWidth())
    cur:SetHeight(24)
    if not frame.sizing then frame:SetHeight(headOf(frame) + 24 + BOTTOM) end
end

local STATUS_TEXT = {planning = "planning", loading = "planning", nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"}

-- Shows or hides the step window (and with it the action strip); the same switch as in the settings.
function UI.SetStepBarShown(shown)
    if not Q.db then return end
    Q.db.ui.stepBarShown = shown and true or false
    UI.RefreshStepBar()
    if UI.ActionStrip and UI.ActionStrip.Refresh then pcall(UI.ActionStrip.Refresh) end
end

function UI.ToggleStepBar()
    if not Q.db then return end
    UI.SetStepBarShown(Q.db.ui.stepBarShown == false)
end

function UI.RefreshStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown == false then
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

    local zone, band = headerTexts(step)
    frame.zone:SetText(zone); frame.band:SetText(band)

    frame.status:Hide(); cur.card:Show()
    frame.title:SetText(titleText(step))
    local cardHeight = fillCard(cur.card, step)
    cur.card:SetHeight(cardHeight)
    local blockHeight = cardHeight + 2 * CARD_Y
    cur:SetWidth(width); cur:SetHeight(blockHeight)

    -- the next steps: as many rows as the height has room for (4 until the player has sized the window)
    local steps = Q.Steps()
    local total = #steps
    local collapsed = cfg().collapsed == true
    local head = headOf(frame)
    local maxHeight = frame.sizing and frame:GetHeight() or cfg().h
    local fit = DEFAULT_ROWS
    if type(maxHeight) == "number" then
        fit = clamp(math.floor((maxHeight - (head + blockHeight + 4) - BOTTOM) / ROW_H), 0, MAX_ROWS)
    end
    local offset = math.max(0, math.min(frame.offset or 0, total - 1 - math.max(1, fit)))
    frame.offset = offset
    local count = collapsed and 0 or math.max(0, math.min(fit, total - 1 - offset))
    local top = head + blockHeight + 4
    for i = #frame.rows + 1, count do newRow(frame, i) end
    for i, row in ipairs(frame.rows) do
        local index = 1 + offset + i
        local next = i <= count and steps[index] or nil
        row.step = next
        if next then
            row:ClearAllPoints(); row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(top + (i - 1) * ROW_H))
            row:SetWidth(width)
            row.num:SetText(index); row.title:SetText(Tx.StepTitle(next))
            row.time:SetText((next.at and step.at) and clock(next.at - step.at) or "")
            row.detail:SetText(rowDetail(next, step))
            row.same:SetShown(next.quest ~= nil and next.quest == step.quest)
            row:Show()
        else
            row:Hide()
        end
    end
    if not frame.sizing then
        frame:SetHeight(head + blockHeight + (count > 0 and 4 + count * ROW_H or 0) + BOTTOM)
    end
    frame.laying = nil
    UI.UpdateStepBarArrow()
end

Q.OnChange(function() UI.RefreshStepBar() end)
