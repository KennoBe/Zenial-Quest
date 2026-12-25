local _, NS = ...
-- The step window: what to do now, where, how far, and what comes next. Three groups from top to bottom, set apart by air
-- and a quiet heading: the card of the current task (gold mark at the left, a square with the creature or a symbol, action,
-- name, place or progress, arrow and distance; under it the use items, the other objectives of the quest and the notes),
-- "Nearby" (targets of other quests in the area) and "Then" (the coming steps with the way to the whole path). What is
-- shown and where it stands comes from UI/StepModel.lua, one model and one layout for the three displays (compact,
-- standard, detailed); the rows are drawn by UI/StepRows.lua, this file has the head, the card and the window itself. The
-- secure buttons over the targets and items belong to UI/Targets.lua. It only reads NS.Quest; the Blizzard quest tracker
-- is not touched. The helpers for hover, click and the right-click menu (UI.StepTooltip, UI.StepClick, UI.StepMenu) are
-- shared with the path window and the map line; they work with entries {step, way}: way = the transport before the step,
-- else the step itself.
local Q, L, Tx, A, V = NS.Quest, NS.Labels, NS.Texts, NS.Adapter, NS.View
local M, R = NS.StepModel, NS.StepRows
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local G = M.G                            -- distances and heights, shared with the layout
local PAD = G.pad
local text, put, textWidth = R.Text, R.Put, R.TextWidth
local WIDTH_DEFAULT, WIDTH_MIN, WIDTH_MAX = 340, 280, 560
local HEIGHT_MIN, HEIGHT_MAX = 100, 760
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
    return M.SPECS[d] and d or "standard"
end

-- Another display starts from its own number of rows: a height set by hand and the opened lists go.
function UI.SetDensity(density)
    if not (Q.db and M.SPECS[density]) then return end
    local c = cfg()
    c.density, c.h, c.more, c.targetsOpen = density, nil, nil, nil
    UI.RefreshStepBar()
end

-- "Nearby" open or folded: the player's choice, else open in the detailed display only.
function UI.SetNearOpen(open)
    cfg().targetsOpen = open and true or false
    if bar then bar.all.near = nil end
    UI.RefreshStepBar()
end

-- More of the coming steps, or the number of the display again.
function UI.ToggleMore()
    cfg().more = not cfg().more or nil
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

local function mapOf(site) return site and A.MapOfZone(Q.Data(), site.zone) or nil end

-- ------------------------------------------------------------------ shared interactions
local function shiftDown() return type(IsShiftKeyDown) == "function" and IsShiftKeyDown() end

-- Quest link into the chat line; true when it went in.
function UI.InsertQuestLink(qid)
    if not qid or type(ChatEdit_InsertLink) ~= "function" then return false end
    ChatEdit_InsertLink(Tx.QuestLink(qid))
    return true
end

-- Game waypoint on the place of an entry; returns the map id, or nil.
function UI.StepWaypoint(entry)
    local site = V.Site(entry)
    local map = mapOf(site)
    if map and site.zx and site.zy then
        A.SetWaypoint(map, site.zx / 100, site.zy / 100)
        return map
    end
end

local function placeLine(tip, site)
    if not (site and site.zx and site.zy) then return end
    local map = mapOf(site)
    local name = map and A.MapName(map)
    tip:AddLine((name and name .. "  " or "") .. string.format("%.1f, %.1f", site.zx, site.zy), Th.PaletteColor("goldDim"))
end

-- What an entry is, in one line: "Fly to Crossroads", "Kill: Dire Mottled Boar 3/10".
function UI.EntryTitle(entry)
    if not entry.way then return Tx.StepTitle(entry.step) end
    local view = V.Card(entry.step, true)
    return view.verb .. (view.type == "hearth" and ": " or " ") .. view.title
end

-- Tooltip of an entry (or of a bare quest). A transport: what it is, where it starts, which step it leads to. A step: the
-- game's quest tooltip, else detail and objectives, and always what is to do; then map and place.
function UI.StepTooltip(owner, entry, qid)
    local tip = R.Tooltip(owner)
    if not tip then return end
    local step = entry and entry.step
    if entry and entry.way then
        tip:AddLine(UI.EntryTitle(entry), Th.PaletteColor("text"))
        local view = V.Card(step, true)
        if view.place then tip:AddLine(view.place, Th.PaletteColor("textSoft")) end
        placeLine(tip, V.Way(step))
        tip:AddLine(L.nextUp .. ": " .. Tx.StepTitle(step), Th.PaletteColor("dim"))
        return tip:Show()
    end
    qid = qid or (step and step.quest)
    if qid and A.QuestTooltip(tip, qid) then
        if step then tip:AddLine(Tx.StepTitle(step), Th.PaletteColor("goldText")) end
    else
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
    placeLine(tip, V.Place(step))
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

-- Left click: shift puts the quest link into the chat; a quest in the log opens in the quest log; a transport and a quest
-- outside the log set the waypoint and open the world map there.
function UI.StepClick(entry, qid)
    qid = qid or (entry and entry.step.quest)
    if qid and shiftDown() then return UI.InsertQuestLink(qid) end
    if qid and not (entry and entry.way) and A.InLog(qid) then return A.OpenQuest(qid) end
    local map = UI.StepWaypoint(entry)
    if map then A.OpenMap(map) end
end

-- Leaves out exactly what the entry stands for: the transport, or the step.
local function isTransport(entry) return entry.way == true or entry.step.kind == "R" end
function UI.SkipLabel(entry) return isTransport(entry) and L.skipWay or L.skipStep end
function UI.SkipEntry(entry)
    if isTransport(entry) then Q.SkipWay(entry.step, not entry.way) else Q.SkipStep(entry.step.key) end
end

-- Right click: waypoint, leave out what the row stands for or its quest, take the last one back; partners: invite, whisper,
-- Community.
function UI.StepMenu(owner, entry)
    local menu = _G.MenuUtil
    if not entry or type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    local step = entry.step
    pcall(menu.CreateContextMenu, owner, function(_, root)
        if V.Site(entry) then root:CreateButton(L.setWaypoint, function() UI.StepWaypoint(entry) end) end
        root:CreateButton(UI.SkipLabel(entry), function() UI.SkipEntry(entry) end)
        if step.quest and not entry.way then root:CreateButton(L.skipQuest, function() Q.SkipQuest(step.quest) end) end
        if Q.CanUndoSkip() then root:CreateButton(L.undoSkip, function() Q.UndoSkip() end) end
        local partners = entry.way and {} or NS.Group.Of(step.quest)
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
function UI.RowClick(owner, entry, button)
    if not entry then return end
    if button == "RightButton" then UI.StepMenu(owner, entry) else UI.StepClick(entry) end
end

-- Scrolls the step window so that the step is the first of the coming steps (used by the map line).
function UI.FocusStep(entry)
    if not bar or not entry or entry.way or cfg().collapsed then return end
    for i, e in ipairs(bar.list or {}) do
        if e.step.key == entry.step.key then bar.offset = i - 1; UI.RefreshStepBar(); return end
    end
end

-- ------------------------------------------------------------------ frame
local function clamp(value, low, high) return math.max(low, math.min(high, value)) end

-- Saved width of the window, inside its limits.
local function windowWidth()
    local w = cfg().w
    return type(w) == "number" and clamp(w, WIDTH_MIN, WIDTH_MAX) or WIDTH_DEFAULT
end

-- The target strip (UI/Targets.lua): the secure buttons in their own frame over this window.
local function strip(name, ...)
    local s = UI.ActionStrip
    if type(s) == "table" and type(s[name]) == "function" then return s[name](...) end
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
        frame:StopMovingOrSizing(); savePosition(frame); strip("Place")
    end)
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
end

-- Everything that is not needed every minute: the whole path, waypoint, left-out steps, display, settings, hide.
function UI.WindowMenu(owner)
    local menu = _G.MenuUtil
    if type(menu) ~= "table" or type(menu.CreateContextMenu) ~= "function" then return end
    pcall(menu.CreateContextMenu, owner, function(_, root)
        local step = Q.Current()
        local entry = step and {step = step, way = step.lead ~= nil or nil}
        root:CreateButton(L.wholePath, function() UI.OpenPath() end)
        if entry and V.Site(entry) then root:CreateButton(L.setWaypoint, function() UI.StepWaypoint(entry) end) end
        if entry then root:CreateButton(UI.SkipLabel(entry), function() Q.SkipNow() end) end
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
    head:SetHeight(G.top + G.meta + G.xp)
    draggable(head, frame)

    frame.menu = K.IconButton(frame, "chevronDown", BUTTON, function(self) UI.WindowMenu(self) end, L.menu)
    V.SetGlyph(frame.menu.icon, "more", "textSoft")
    frame.fold = K.IconButton(frame, "chevronDown", BUTTON, function() UI.ToggleFold() end, L.foldSteps)
    frame.skip = K.IconButton(frame, "chevronRight", BUTTON, function() Q.SkipNow() end, L.skipStep)
    V.SetGlyph(frame.skip.icon, "skip", "textSoft")
    frame.menu:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -4)
    frame.fold:SetPoint("RIGHT", frame.menu, "LEFT", 0, 0)
    frame.skip:SetPoint("RIGHT", frame.fold, "LEFT", 0, 0)
    local level = head.GetFrameLevel and head:GetFrameLevel() or 1            -- above the head, which would take their clicks
    for _, b in ipairs({frame.skip, frame.fold, frame.menu}) do if b.SetFrameLevel then b:SetFrameLevel(level + 3) end end

    -- the zone itself opens the choice of the region: name and arrow react together
    local zone = CreateFrame("Button", nil, head)
    frame.zoneButton = zone
    zone:SetPoint("TOPLEFT", head, "TOPLEFT", 0, 0); zone:SetHeight(G.top)
    frame.zone = R.Size(text(head, "body", "text"), R.SIZE.zone, 16)
    frame.zone:SetPoint("LEFT", head, "TOPLEFT", PAD, -(G.top / 2 + 1))
    zone.arrow = K.Icon(zone, "chevronDown", 12, "dim")
    zone.arrow:SetPoint("LEFT", frame.zone, "RIGHT", 4, 0)
    zone:SetScript("OnClick", function(self) UI.ZoneMenu(self) end)
    zone:SetScript("OnEnter", function(self)
        if not self.arrow:IsShown() then return end
        Th.Tint(frame.zone, "SetTextColor", "goldText"); Th.Tint(self.arrow, "SetVertexColor", "gold")
        local tip = _G.GameTooltip
        if not (tip and tip.SetOwner) then return end
        tip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        tip:AddLine(self.full or "", Th.PaletteColor("text"))
        if self.band then tip:AddLine(self.band, Th.PaletteColor("dim")) end
        tip:AddLine(L.chooseZone, Th.PaletteColor("textSoft")); tip:Show()
    end)
    zone:SetScript("OnLeave", function(self)
        Th.Tint(frame.zone, "SetTextColor", "text"); Th.Tint(self.arrow, "SetVertexColor", "dim"); UI.HideTooltip()
    end)
    draggable(zone, frame)

    frame.band = text(head, "caption", "dim")                     -- the levels of the region, beside its name when there is room
    frame.eta = text(head, "caption", "textSoft")                 -- when the next level comes
    frame.level = text(head, "caption", "textSoft", "RIGHT")
    frame.level:SetPoint("TOPRIGHT", head, "TOPRIGHT", -PAD, -(G.top - 2))
    -- experience: the own part of the level (quiet) and the part the next steps add (gold), as the lower edge of the head
    local xp = CreateFrame("Button", nil, head)
    frame.xp = xp
    xp:SetHeight(G.meta + G.xp)
    xp:SetPoint("BOTTOMLEFT", head, "BOTTOMLEFT", 1, 0); xp:SetPoint("BOTTOMRIGHT", head, "BOTTOMRIGHT", -1, 0)
    xp.track = xp:CreateTexture(nil, "BORDER"); xp.track:SetHeight(G.xp)
    xp.track:SetPoint("BOTTOMLEFT", xp, "BOTTOMLEFT", 0, 0); xp.track:SetPoint("BOTTOMRIGHT", xp, "BOTTOMRIGHT", 0, 0)
    Th.Tint(xp.track, "SetColorTexture", "line")
    xp.fill = xp:CreateTexture(nil, "ARTWORK"); xp.fill:SetHeight(G.xp)
    xp.fill:SetPoint("BOTTOMLEFT", xp, "BOTTOMLEFT", 0, 0)
    Th.Tint(xp.fill, "SetColorTexture", "dim", .6)
    xp.gain = xp:CreateTexture(nil, "ARTWORK"); xp.gain:SetHeight(G.xp)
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
    cur:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cur:SetHeight(G.square + 2 * G.squareY)
    draggable(cur, frame)
    cur:SetScript("OnClick", function(self, button) UI.RowClick(self, self.entry, button) end)
    cur:SetScript("OnEnter", function(self) if self.entry then UI.StepTooltip(self, self.entry) end end)
    cur:SetScript("OnLeave", UI.HideTooltip)
    -- the gold mark of the active step: the one strong accent of the window
    cur.mark = cur:CreateTexture(nil, "ARTWORK"); cur.mark:SetWidth(3)
    cur.mark:SetPoint("TOPLEFT", cur, "TOPLEFT", 1, -G.squareY)
    cur.mark:SetHeight(G.square)
    Th.Tint(cur.mark, "SetColorTexture", "gold")
    -- the square: the creature, else the symbol of the step; the secure target button of the strip lies over it
    cur.square = CreateFrame("Frame", nil, cur)
    cur.square:SetSize(G.square, G.square); cur.square:SetPoint("TOPLEFT", cur, "TOPLEFT", PAD, -G.squareY)
    cur.square.edge = cur.square:CreateTexture(nil, "BACKGROUND"); cur.square.edge:SetAllPoints()
    cur.square.edgeColour = "edge"; Th.Tint(cur.square.edge, "SetColorTexture", "edge")
    cur.square.fill = cur.square:CreateTexture(nil, "BORDER")
    cur.square.fill:SetPoint("TOPLEFT", cur.square, "TOPLEFT", 1, -1); cur.square.fill:SetPoint("BOTTOMRIGHT", cur.square, "BOTTOMRIGHT", -1, 1)
    Th.Tint(cur.square.fill, "SetColorTexture", "inset")
    R.Hover(cur.square, true)
    cur.glyph = K.Icon(cur.square, "check", 24, "gold"); cur.glyph:SetPoint("CENTER", cur.square, "CENTER", 0, 0)

    frame.lead = text(cur, "caption", "goldDim")
    frame.title = R.Size(text(cur, "heading", "goldText"), R.SIZE.goal, G.title)
    frame.ruler = R.Size(text(cur, "heading", "goldText"), R.SIZE.goal, G.title); frame.ruler:Hide()      -- only measures the words of a name
    frame.where = text(cur, "caption", "textSoft")
    frame.progress = K.ProgressBar(cur, {width = 100, height = G.bar})
    frame.count = R.Size(text(cur, "caption", "text", "RIGHT"), R.SIZE.fact, G.third); frame.count:SetWidth(G.side)
    frame.arrow = K.Icon(cur, "chevronRight", 18, "gold")
    frame.arrow:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -(G.squareY - 4))
    frame.distance = R.Size(text(cur, "caption", "goldBright", "RIGHT"), R.SIZE.fact, 16); frame.distance:SetWidth(G.way - 20)
    frame.distance:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -(G.squareY + 14))
    frame.status = K.Text(cur, "", "body", "textSoft")            -- instead of the card: planning, nothing left, no data
    frame.status:SetJustifyH("LEFT"); frame.status:SetJustifyV("TOP"); frame.status:SetWordWrap(true); frame.status:Hide()
end

local function build()
    local frame = CreateFrame("Frame", "ZenialQuestStepBar", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar = frame
    frame.offset, frame.all, frame.pools = 0, {}, {}
    for _, kind in ipairs(R.KINDS) do frame.pools[kind] = {} end
    frame.rows, frame.targets, frame.items, frame.lines = frame.pools["next"], frame.pools.target, frame.pools.item, frame.pools.line
    frame.Drag = function(widget) draggable(widget, frame) end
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
        if self.sizing then UI.RefreshStepBar() end
    end)
    buildHead(frame)
    buildCard(frame)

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

    -- experience: the line follows the game's events, the layout is not touched. When a fight begins (the frames are not
    -- locked yet) and when it ends everything is laid out anew; bags and the lead of the group change the buttons.
    frame.events = CreateFrame("Frame")
    for _, name in ipairs({"PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED",
        "BAG_UPDATE_COOLDOWN", "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED"}) do
        pcall(frame.events.RegisterEvent, frame.events, name)
    end
    frame.events:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_XP_UPDATE" or event == "PLAYER_LEVEL_UP" then return UI.UpdateStepBarXp() end
        if event == "BAG_UPDATE_COOLDOWN" then return R.UpdateItems(frame) end
        if event == "PLAYER_REGEN_DISABLED" then                 -- the buttons cannot follow the window in the fight
            if frame.sizing then return finishSizing(frame) end
            if frame.moving then frame.moving = nil; frame:StopMovingOrSizing(); savePosition(frame) end
        end
        UI.RefreshStepBar()
    end)

    local since, slow = 0, 0
    frame:SetScript("OnUpdate", function(self, elapsed)
        if self.moving then strip("Place") end               -- the target strip follows the window while it is dragged
        since = since + elapsed
        if since < TICK then return end
        slow = slow + since
        since = 0
        UI.UpdateStepBarArrow()
        if slow >= SLOW_TICK then
            slow = 0
            if self.step and M.NearChanged() then UI.RefreshStepBar() else UI.UpdateTargetDistances() end
        end
    end)
    strip("Attach", frame)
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
    if step and UI.Arrow then distance, bearing = UI.Arrow.Locate(step, step.lead ~= nil) end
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

-- Distances of the shown creatures, about once a second and after every layout. The card has its own.
function UI.UpdateTargetDistances()
    if not (bar and bar:IsShown()) then return end
    local world, px, py, continent = M.Here()
    for _, b in ipairs(bar.targets) do
        if b:IsShown() and b.row then
            local d = world and M.Yards(b.row, world, px, py, continent)
            b.dist:SetText(d and string.format(L.yards, math.floor(d + 0.5)) or "")
        end
    end
end

-- ------------------------------------------------------------------ experience
-- The level line of the head: own level with percent, when the next level comes ("Level 8 in about 31 min", only when the
-- path says it), the line's part the character has, the part the next steps add (the level at the end of the third step,
-- at most the end of this level). What is missing stands in the tooltip. Own
-- frames and texts only; the events call it without a new layout.
function UI.UpdateStepBarXp()
    local frame = bar
    if not (frame and frame.xp) then return end
    local p, steps = A.Player(), Q.Steps()
    local j, level, seconds = M.NextLevel(steps, p.level)
    if frame.step == nil then j = nil end
    local eta = j and string.format(L.levelIn, level, V.About(seconds)) or ""
    frame.eta:SetText(eta)
    if textWidth(frame.eta) > (frame.etaRoom or 0) then frame.eta:SetText("") end      -- the tooltip of the line has it
    local shown = frame.step ~= nil and p.xpMax > 0
    frame.xp.fill:SetShown(shown)
    if not shown then
        frame.xp.gain:Hide()
        frame.level:SetText(frame.step ~= nil and string.format(L.level, p.level) or "")
        frame.xp.lines = nil
        return
    end
    local own = clamp(p.xp / p.xpMax, 0, 1)
    local gain, counted = 0, 0
    for i = math.min(3, #steps), 2, -1 do                    -- the third step, else the last one with a level
        local after = steps[i].level
        if after then
            gain = clamp(math.min(after, p.level + 1) - (p.level + own), 0, 1 - own)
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
    if j then lines[#lines + 1] = string.format(j == 1 and L.stepsToLevelOne or L.stepsToLevelMany, j, level, V.About(seconds)) end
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

-- The head: the region with its levels, and in the level line when the next level comes and the own level. The low head
-- (compact display, lowest window) has one line: the next level stands beside the region when there is room.
local function fillHead(frame, step, width, compact)
    local height = compact and G.top + G.xp or G.top + G.meta + G.xp
    frame.header:SetHeight(height)
    frame.xp:SetHeight(compact and G.xp + 4 or G.meta + G.xp)
    frame.skip:SetShown(step ~= nil)
    frame.skip.zenialTooltip = step and (step.lead or step.kind == "R") and L.skipWay or L.skipStep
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
    local band = step and from and to and to > 0
        and (from >= to and string.format(L.level, to) or string.format(L.levelRange, math.max(1, from), to)) or nil
    frame.zoneButton.band = band
    local left, free = PAD + wide + (choice and 20 or 0) + 8, room - wide - 12        -- what is left in the first line
    frame.band:SetText(band or "")
    frame.band:SetShown(not compact and band ~= nil and textWidth(frame.band) <= free)
    put(frame.band, frame.header, left, 9)
    frame.level:SetShown(not compact)
    frame.eta:SetShown(step ~= nil)
    if compact then
        put(frame.eta, frame.header, left, 9)
        frame.etaRoom = free
    else
        put(frame.eta, frame.header, PAD, G.top - 2)
        frame.etaRoom = width - 2 * PAD - 100                     -- "Level 60, 100%" at the right
    end
    return height
end

-- How many lines the name of the card needs in a width, and whether a single word is longer than the line: words side by
-- side as the client wraps them, measured once per name.
local measured = {}
local function titleLines(frame, name)
    if measured.name ~= name then
        measured = {name = name}
        for word in string.gmatch(name, "%S+") do
            frame.ruler:SetText(word)
            measured[#measured + 1] = textWidth(frame.ruler)
        end
        frame.ruler:SetText("x x"); local gap = textWidth(frame.ruler)
        frame.ruler:SetText("xx"); measured.gap = math.max(1, gap - textWidth(frame.ruler))
    end
    return function(width)
        local lines, used, broken = 1, 0, false
        for _, wide in ipairs(measured) do
            if used > 0 and used + measured.gap + wide > width then lines, used = lines + 1, 0 end
            used = used + (used > 0 and measured.gap or 0) + wide
            broken = broken or wide > width
        end
        return lines, broken
    end
end

-- Texts and progress of the card, at the places the layout gives.
local function fillCard(frame, r, width)
    local cur, view = frame.current, r.now
    local y0 = r.squareY
    V.SetGlyph(cur.glyph, view.type, "gold")
    R.Portrait(cur.square, view.npc, cur.glyph, G.square - 2)
    cur.square:ClearAllPoints(); cur.square:SetPoint("TOPLEFT", cur, "TOPLEFT", PAD, -y0)
    cur.mark:ClearAllPoints(); cur.mark:SetPoint("TOPLEFT", cur, "TOPLEFT", 1, -y0)
    local leadRight = view.site and G.way + PAD + 6 or PAD
    frame.lead:SetText(view.forQuest and string.format(L.forQuest, view.verb, view.forQuest) or view.verb)
    if view.forQuest and textWidth(frame.lead) > width - G.textX - leadRight then
        frame.lead:SetText(view.verb)                            -- the whole quest name does not fit: the action alone, the name is in the tooltip
    end
    put(frame.lead, cur, G.textX, y0 - 2, leadRight)
    local lines = r.titleLines
    frame.title:SetWordWrap(lines > 1)
    if frame.title.SetMaxLines then frame.title:SetMaxLines(lines) end
    frame.title:SetJustifyV(lines > 1 and "TOP" or "MIDDLE"); frame.title:SetHeight(G.title * lines)
    frame.title:SetText(view.title or "")
    put(frame.title, cur, G.textX, y0 + 12, PAD)
    local y, counted = r.thirdY, view.need ~= nil and view.need > 1
    local where = view.place
    if counted and view.have > 0 then where = nil end          -- on the way the place, on the spot the progress
    if r.cardHead < y + G.third then where, counted = nil, false end        -- a longer name in the fight, the head cannot grow
    frame.count:SetShown(counted)
    if counted then
        frame.count:SetText(view.have .. " / " .. view.need)
        frame.count:ClearAllPoints(); frame.count:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -y)
    end
    frame.where:SetText(where or ""); frame.where:SetShown(where ~= nil)
    if where then put(frame.where, cur, G.textX, y, counted and G.side + PAD + 6 or PAD) end
    frame.progress:SetShown(counted and not where)
    if counted and not where then
        frame.progress:ClearAllPoints(); frame.progress:SetPoint("TOPLEFT", cur, "TOPLEFT", G.textX, -(y + (G.third - G.bar) / 2))
        frame.progress:SetBarWidth(width - G.textX - G.side - PAD - 6); frame.progress:SetValue(view.have, view.need)
    end
    cur.mark:SetHeight(math.max(G.square, r.cardHead - y0 - G.under))
    frame.arrow:ClearAllPoints(); frame.arrow:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD, -(y0 - 4))
    frame.distance:ClearAllPoints(); frame.distance:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -PAD - 20, -(y0 - 3))
end

local function showCard(frame, shown)
    local cur = frame.current
    cur.mark:SetShown(shown); cur.square:SetShown(shown)
    frame.lead:SetShown(shown); frame.title:SetShown(shown)
    frame.status:SetShown(not shown)
    if shown then return end
    frame.where:Hide(); frame.count:Hide(); frame.progress:Hide(); frame.arrow:Hide(); frame.distance:SetText("")
end

-- Instead of the card: planning, nothing left, no data.
local function showStatus(frame, message, width, path)
    frame.step, frame.currentKey, frame.list = nil, nil, nil
    local cur = frame.current
    cur.step, cur.entry = nil, nil
    local top = fillHead(frame, nil, width, true)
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
    R.Draw(frame, path and {{kind = "foot", y = top + height, h = G.foot}} or {})
    if not frame.sizing then frame:SetHeight(top + height + (path and G.foot or 0)) end
end

local STATUS_TEXT = {planning = "planning", loading = "planning", nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"}

-- Instances: the window is out of the way there (setting, on), unless the path itself leads into dungeons or the player
-- asked for it with the minimap icon. The wish ends with the next loading screen.
local shownInside = false
local function outOfPlace()
    if Q.db.ui.hideInstances == false then return false end
    local kind = A.Instance()
    if not kind then return false end
    local section = Q.route and Q.route.section                -- a dungeon chosen as the route counts without the switch
    return not (kind == "party" and (Q.Option("dungeons") == true or (section ~= nil and section.kind == "dungeon")))
end
local function hiddenByInstance() return not shownInside and outOfPlace() end

-- Shows or hides the step window (and with it the target strip); the same switch as in the settings.
function UI.SetStepBarShown(shown)
    if not Q.db then return end
    Q.db.ui.stepBarShown = shown and true or false
    if shown and outOfPlace() then shownInside = true end    -- switched on inside: the player wants to see it there
    UI.RefreshStepBar()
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

-- For other ZENIAL addons: whether the window is on the screen with a current step.
local public = type(_G.ZenialQuest) == "table" and _G.ZenialQuest or {}
_G.ZenialQuest = public
function public.StepWindowShown() return bar ~= nil and bar:IsVisible() and bar.step ~= nil end

-- Map id of the game and position 0..1 of a site, nothing without one.
local function pointOf(site)
    local mapID = site and A.MapOfZone(Q.Data(), site.zone)
    if mapID and site.zx and site.zy then return mapID, site.zx / 100, site.zy / 100 end
end

-- The path as plain values, read by ZENIAL Community for the Companion: {now = entry, next = {entry, ...}}, at most `count`
-- coming steps. nil without a path and where the step window is out of place (instances); the switch that hides the window
-- does not matter. entry = {type, title, have, need, mapID, x, y (0..1)}, a coming one also {detail}, the current one
-- {quest (the objective belongs to), place, wide, high (yards of the whole map, for a distance)}.
function public.Path(count)
    local first = Q.db and Q.Steps()[1]
    if not first or hiddenByInstance() then return nil end
    local way = first.lead ~= nil
    local card = V.Card(first, way)
    local now = {type = card.type, title = card.title, quest = card.forQuest, place = card.place, have = card.have, need = card.need}
    now.mapID, now.x, now.y = pointOf(card.site)
    local world = now.mapID and Q.route.world
    if world then
        local x0, y0 = world:WorldPos(card.site.zone, 0, 0)
        local x1, y1 = world:WorldPos(card.site.zone, 100, 100)
        if x0 and x1 then now.wide, now.high = math.abs(y1 - y0), math.abs(x1 - x0) end
    end
    local coming, steps = {}, Q.Steps()
    for i = way and 1 or 2, #steps do                       -- after a flight or a ship comes the first step itself
        if #coming >= count then break end
        local step = steps[i]
        local entry = {type = V.Type(step), title = V.Title(step), detail = V.Detail(step)}
        entry.have, entry.need = V.Progress(step)
        entry.mapID, entry.x, entry.y = pointOf(V.Place(step))
        coming[#coming + 1] = entry
    end
    return {now = now, next = coming}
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

-- Lays the window out anew: model, layout, cells, buttons. In combat the secure buttons stay where they are, so the
-- layout keeps their places (frame.applied, the last one before the fight) and puts the state of now into them.
function UI.RefreshStepBar()
    if not Q.db then return end
    if Q.db.ui.stepBarShown == false or hiddenByInstance() then
        if bar then bar:Hide(); strip("Apply", nil) end
        if not A.Combat() and bar then bar.applied = nil end
        return
    end
    local frame = bar or build()
    frame:Show()
    -- width and display would move the buttons: not in combat
    local fighting = A.Combat()
    local density = fighting and frame.density or UI.Density()
    frame.density = density
    Th.Tint(frame, "SetBackdropColor", "panel", cfg().alpha or 0.92)
    if not frame.sizing and not fighting then frame:SetWidth(windowWidth()) end
    local width = frame:GetWidth()
    local key = STATUS_TEXT[Q.status]
    local model = not key and M.Build() or nil
    if not model then
        showStatus(frame, not key and Tx.FullLog(Q.route) or L[key or "done"], width, key == nil and #Q.OffPath() > 0)
        strip("Apply", nil)
        if not fighting then frame.applied = nil end
        return
    end

    local cur, step, now, c = frame.current, model.now.step, model.now, cfg()
    local nowKey = step.key .. (now.way and ":" .. (step.lead.key or "way") or "")
    if frame.currentKey ~= nowKey then
        frame.currentKey, frame.offset, frame.all = nowKey, 0, {}
        if not fighting then Th.Reveal(cur, 0, FADE) end
    end
    frame.step, cur.step, cur.entry = step, step, now.entry
    local r = M.Layout(model, {width = width, density = density, limit = frame.sizing and frame:GetHeight() or c.h, nearOpen = c.targetsOpen,
        more = not frame.sizing and c.more == true, collapsed = c.collapsed == true, offset = frame.offset, all = frame.all,
        titleLines = titleLines(frame, now.title or ""), fixed = fighting and (frame.applied or M.NOTHING) or nil,
        screen = fighting and frame.GetTop and frame:GetTop() or nil})
    frame.list, frame.offset, frame.layout = r.list, r.offset or 0, r
    fillHead(frame, step, width, r.compactHead)
    UI.UpdateStepBarXp()
    showCard(frame, true)
    cur:ClearAllPoints(); cur:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -r.top)
    cur:SetWidth(width); cur:SetHeight(r.cardHeight)
    fillCard(frame, r, width)
    frame.fold:SetShown(#r.list > 0)
    -- the fold button: open list = arrow down, folded = arrow right (as the sections of the path window)
    Th.SetIcon(frame.fold.icon, c.collapsed and "chevronRight" or "chevronDown", "textSoft")
    frame.fold.zenialTooltip = c.collapsed and L.unfoldSteps or L.foldSteps
    R.Draw(frame, r.cells)
    R.widgets[now] = cur.square
    if not frame.sizing then frame:SetHeight(r.height) end
    if not fighting then frame.applied = r end
    UI.UpdateStepBarArrow()
    UI.UpdateTargetDistances()
    strip("Apply", r)
end

local loading = CreateFrame("Frame")
loading:RegisterEvent("PLAYER_ENTERING_WORLD")
loading:SetScript("OnEvent", function()
    shownInside = false
    if Q.db then UI.RefreshStepBar() end
end)

Q.OnChange(function() UI.RefreshStepBar() end)
