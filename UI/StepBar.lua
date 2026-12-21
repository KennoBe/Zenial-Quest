local _, NS = ...
-- The step window: zone and level band on top, the current step with its live objectives, then the next steps on a
-- thin gold rail. It only reads NS.Quest; the Blizzard quest tracker is not touched. The helpers for hover, click and
-- the right-click menu (UI.StepTooltip, UI.StepClick, UI.StepMenu) are shared with the path window and the map line.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local WIDTH, NEXT = 330, 4
local HEADER_H, ROW_H, LINE_H, EVENT_H = 28, 18, 16, 14
local RAIL_X, TEXT_X = 15, 44        -- centre of the rail; left edge of the texts under the step number
local MAX_OBJECTIVES, MAX_EVENTS = 6, 2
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
        frame:SetPoint("TOPLEFT", UIParent, "CENTER", 360 - WIDTH / 2, 100)   -- right of the middle, never the top left
    end
end

-- Children with a mouse handler of their own still drag the window.
local function draggable(widget, frame)
    widget:RegisterForDrag("LeftButton")
    widget:SetScript("OnDragStart", function()
        if not A.Combat() then frame:StartMoving() end          -- the action strip cannot follow in combat
    end)
    widget:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing(); savePosition(frame); placeStrip()
    end)
end

local function text(parent, role, key, x, y, width, justify)
    local fs = K.Text(parent, "", role, key)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    fs:SetWidth(width); fs:SetHeight(role == "body" and 16 or 14)
    fs:SetWordWrap(false); fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function newObjective(cur, i)
    local line = {}
    line.text = text(cur, "caption", "textSoft", TEXT_X, 0, 166)
    line.bar = K.ProgressBar(cur, {width = 60, height = 3})
    line.count = text(cur, "caption", "dim", WIDTH - 44, 0, 34, "RIGHT")
    line.count:ClearAllPoints()
    cur.lines[i] = line
    return line
end

local function build()
    local frame = CreateFrame("Frame", "ZenialQuestStepBar", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar = frame
    frame.offset = 0
    frame:SetSize(WIDTH, 120)
    frame:SetFrameStrata("MEDIUM"); frame:SetMovable(true); frame:SetClampedToScreen(true)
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

    -- the rail: one thin line down the left edge, the steps sit on it as nodes
    frame.rail = frame:CreateTexture(nil, "ARTWORK")
    frame.rail:SetWidth(2)
    Th.Tint(frame.rail, "SetColorTexture", "goldDim")

    -- header: zone and level band; a click folds the list away
    frame.header = CreateFrame("Button", nil, frame)
    frame.header:SetHeight(HEADER_H)
    frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0); frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -76, 0)
    frame.header:SetScript("OnClick", function()
        cfg().collapsed = not cfg().collapsed or nil
        UI.RefreshStepBar()
    end)
    draggable(frame.header, frame)
    -- the region name itself opens the choice of zone blocks
    frame.zoneButton = CreateFrame("Button", nil, frame.header)
    frame.zoneButton:SetPoint("TOPLEFT", frame.header, "TOPLEFT", 0, 0)
    frame.zoneButton:SetPoint("BOTTOMLEFT", frame.header, "BOTTOMLEFT", 0, 0)
    frame.zoneButton:SetWidth(WIDTH - 76 - 50)
    frame.zoneButton:SetScript("OnClick", function(self) UI.ZoneMenu(self) end)
    frame.zoneButton:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) or #Q.SectionChoices() == 0 then return end
        tip:SetOwner(self, "ANCHOR_BOTTOMLEFT"); tip:SetText(L.chooseZone); tip:Show()
    end)
    frame.zoneButton:SetScript("OnLeave", function() if _G.GameTooltip then _G.GameTooltip:Hide() end end)
    draggable(frame.zoneButton, frame)
    frame.zone = K.Text(frame.header, "", "heading", "text")
    frame.zone:SetPoint("LEFT", frame.header, "LEFT", 12, 0); frame.zone:SetWidth(WIDTH - 76 - 12 - 50)
    frame.zone:SetHeight(16); frame.zone:SetWordWrap(false); frame.zone:SetJustifyH("LEFT")
    frame.band = K.Text(frame.header, "", "caption", "dim")
    frame.band:SetPoint("RIGHT", frame.header, "RIGHT", -4, 0); frame.band:SetWidth(46)
    frame.band:SetHeight(14); frame.band:SetJustifyH("RIGHT")

    frame.waypoint = K.IconButton(frame, "pin", 22, function() UI.StepWaypoint(Q.Current()) end, L.waypoint)
    frame.skip = K.IconButton(frame, "close", 22, function()
        local step = Q.Current()
        if step then Q.SkipStep(step.key) end
    end, L.skip)
    frame.path = K.IconButton(frame, "quests", 22, function() UI.TogglePath() end, L.openPath)
    frame.path:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -3)
    frame.skip:SetPoint("RIGHT", frame.path, "LEFT", -2, 0)
    frame.waypoint:SetPoint("RIGHT", frame.skip, "LEFT", -2, 0)

    -- the current step
    local cur = CreateFrame("Button", nil, frame)
    frame.current = cur
    cur.lines, cur.events = {}, {}
    cur:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -HEADER_H); cur.headY = HEADER_H; cur:SetWidth(WIDTH); cur:SetHeight(40)
    draggable(cur, frame)
    cur:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
    cur:SetScript("OnEnter", function(self) if self.step then UI.StepTooltip(self, self.step) end end)
    cur:SetScript("OnLeave", UI.HideTooltip)
    frame.node = K.Dot(cur, "gold", 10)
    frame.node:SetPoint("CENTER", cur, "TOPLEFT", RAIL_X, -10)
    frame.num = text(cur, "body", "text", 24, 2, 20)
    frame.title = text(cur, "body", "text", TEXT_X, 2, 202)
    frame.arrow = K.Icon(cur, "chevronRight", 16, "gold")
    frame.arrow:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -62, -2)
    frame.distance = text(cur, "caption", "textSoft", WIDTH - 62, 3, 52, "RIGHT")
    frame.distance:ClearAllPoints(); frame.distance:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -10, -3)

    -- the next steps
    frame.rows = {}
    for i = 1, NEXT do
        local row = CreateFrame("Button", nil, frame)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetSize(WIDTH, ROW_H)
        row.hover = row:CreateTexture(nil, "BACKGROUND"); row.hover:SetAllPoints()
        Th.Tint(row.hover, "SetColorTexture", "hover", .09); row.hover:Hide()
        row.node = K.Dot(row, "goldDim", 8)
        row.node:SetPoint("CENTER", row, "TOPLEFT", RAIL_X, -ROW_H / 2)
        row.num = text(row, "body", "muted", 24, 1, 20)
        row.title = text(row, "body", "muted", TEXT_X + 2, 1, 226)
        row.time = text(row, "caption", "muted", WIDTH - 58, 2, 48, "RIGHT")
        row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10, -2)
        draggable(row, frame)
        row:SetScript("OnClick", function(self, button) UI.RowClick(self, self.step, button) end)
        row:SetScript("OnEnter", function(self) self.hover:Show(); if self.step then UI.StepTooltip(self, self.step) end end)
        row:SetScript("OnLeave", function(self) self.hover:Hide(); UI.HideTooltip() end)
        frame.rows[i] = row
    end

    local since = 0
    frame:SetScript("OnUpdate", function(_, elapsed)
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

local function hideLines(cur, firstObjective, firstEvent)
    for i = firstObjective, #cur.lines do
        local line = cur.lines[i]
        line.text:Hide(); line.bar:Hide(); line.count:Hide()
    end
    for i = firstEvent, #cur.events do cur.events[i]:Hide() end
end

-- Objective lines, or the detail line, then the events before the step. Returns the height used.
local function fillCurrent(cur, step)
    local y = 22
    local objectives = {}
    if step.quest and (step.kind == "O" or step.kind == "T") then objectives = A.QuestObjectives(step.quest) end
    local shown = 0
    if #objectives > 0 then
        for i, o in ipairs(objectives) do
            if i > MAX_OBJECTIVES then break end
            local line = cur.lines[i] or newObjective(cur, i)
            -- the game's line ends in "3/10"; the count is shown beside the bar instead
            line.text:SetText((o.text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")))
            Th.Tint(line.text, "SetTextColor", o.finished and "success" or "textSoft")
            line.text:ClearAllPoints(); line.text:SetPoint("TOPLEFT", cur, "TOPLEFT", TEXT_X, -y); line.text:Show()
            if o.need > 0 then
                local done = o.finished and o.need or o.done
                line.bar:ClearAllPoints(); line.bar:SetPoint("TOPLEFT", cur, "TOPLEFT", 218, -(y + 6))
                line.bar:SetValue(done, o.need); line.bar:SetTone(o.finished and "success" or "gold"); line.bar:Show()
                line.count:ClearAllPoints(); line.count:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -10, -y - 1)
                line.count:SetText(done .. "/" .. o.need); line.count:Show()
            else
                line.bar:Hide(); line.count:Hide()
            end
            shown, y = i, y + LINE_H
        end
    else
        local detail = Tx.StepDetail(step)
        if detail then
            local line = cur.lines[1] or newObjective(cur, 1)
            line.text:SetText(detail); Th.Tint(line.text, "SetTextColor", "textSoft")
            line.text:ClearAllPoints(); line.text:SetPoint("TOPLEFT", cur, "TOPLEFT", TEXT_X, -y); line.text:Show()
            line.bar:Hide(); line.count:Hide()
            shown, y = 1, y + LINE_H
        end
    end
    local events = 0
    for _, ev in ipairs(step.before or {}) do
        local line = Tx.EventText(ev)
        if line and events < MAX_EVENTS then
            events = events + 1
            local fs = cur.events[events]
            if not fs then fs = text(cur, "caption", "dim", TEXT_X, 0, WIDTH - TEXT_X - 10); cur.events[events] = fs end
            fs:SetText(line)
            fs:ClearAllPoints(); fs:SetPoint("TOPLEFT", cur, "TOPLEFT", TEXT_X, -y); fs:Show()
            y = y + EVENT_H
        end
    end
    hideLines(cur, shown + 1, events + 1)
    return y + 6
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
    frame.title:SetText(message); frame.title:SetWidth(WIDTH - TEXT_X - 10)
    Th.Tint(frame.title, "SetTextColor", "textSoft")
    frame.title:ClearAllPoints(); frame.title:SetPoint("TOPLEFT", cur, "TOPLEFT", 12, -2)
    frame.node:Hide(); frame.num:Hide(); frame.arrow:Hide(); frame.distance:SetText("")
    hideLines(cur, 1, 1)
    for _, row in ipairs(frame.rows) do row:Hide() end
    frame.rail:Hide()
    frame.waypoint:Hide(); frame.skip:Hide()
    cur:SetHeight(24)
    frame:SetHeight(headOf(frame) + 24 + 8)
end

local STATUS_TEXT = {planning = "planning", loading = "planning", nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"}

function UI.RefreshStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown == false then
        if bar then bar:Hide() end
        return
    end
    local frame = bar or build()
    frame:Show()
    Th.Tint(frame, "SetBackdropColor", "panel", cfg().alpha or 0.92)
    local key = STATUS_TEXT[Q.status]
    if key then return showStatus(frame, L[key]) end
    local step = Q.Current()
    if not step then return showStatus(frame, L.done) end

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

    frame.node:Show(); frame.num:Show(); frame.num:SetText("1")
    frame.title:SetWidth(202); frame.title:SetText(titleText(step))
    Th.Tint(frame.title, "SetTextColor", "text")
    frame.title:ClearAllPoints(); frame.title:SetPoint("TOPLEFT", cur, "TOPLEFT", TEXT_X, -2)
    local blockHeight = fillCurrent(cur, step)
    cur:SetHeight(blockHeight)

    -- the next steps, a window of NEXT rows into the rest of the list
    local steps = Q.Steps()
    local total = #steps
    local collapsed = cfg().collapsed == true
    local offset = math.max(0, math.min(frame.offset or 0, total - 1 - NEXT))
    frame.offset = offset
    local count = collapsed and 0 or math.min(NEXT, total - 1 - offset)
    local head = headOf(frame)
    local top = head + blockHeight + 4
    for i, row in ipairs(frame.rows) do
        local index = 1 + offset + i
        local next = i <= count and steps[index] or nil
        row.step = next
        if next then
            row:ClearAllPoints(); row:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(top + (i - 1) * ROW_H))
            row.num:SetText(index); row.title:SetText(Tx.StepTitle(next))
            row.time:SetText((next.at and step.at) and clock(next.at - step.at) or "")
            row:Show()
        else
            row:Hide()
        end
    end
    if count > 0 then
        frame.rail:ClearAllPoints()
        frame.rail:SetPoint("TOPLEFT", frame, "TOPLEFT", RAIL_X - 1, -(head + 10))
        frame.rail:SetHeight(top + (count - 1) * ROW_H + ROW_H / 2 - (head + 10))
        frame.rail:Show()
    else
        frame.rail:Hide()
    end
    frame:SetHeight(head + blockHeight + (count > 0 and 4 + count * ROW_H or 0) + 8)
    UI.UpdateStepBarArrow()
end

Q.OnChange(function() UI.RefreshStepBar() end)
