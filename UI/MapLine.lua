local _, NS = ...
-- Path on the world map: a thin line from the player through the next steps, a small numbered pin per step. Own frames
-- on the map canvas (as in probe ZQ-P06); no Blizzard map frame, pin or tracker is changed. Pins and line keep their
-- size on the screen at every zoom: the canvas scales with the zoom, so pins take 1 / scale and the line thickness
-- is divided by it. Pins that would touch merge into one with the range of their numbers. A quest step has its number, a
-- transport (flight master, harbour) and the kills for a level have their symbol. A pin stands for entries {step, way}.
-- Nothing is computed while the map is closed (its canvas has size 0 then). On OpenMap's stitched map, points of
-- neighbouring zones are placed through OpenMapAPI, above its art (same approach as the Community map pins).
local Q, A, T = NS.Quest, NS.Adapter, NS.Texts
local Theme, K = NS.Theme, NS.Kit

local MAX_POINTS = 10
local TICK = 0.25               -- seconds between two looks at the open map (map change, resize, player moved)
local PIN = 14                  -- pin size on the screen
local THICKNESS = 2             -- line width on the screen
local MERGE = 16                -- pins closer than this many screen pixels become one
local GLYPH = 12                -- symbol of a transport or of the kills for a level
local OWN_SYMBOL = {fly = true, ship = true, zeppelin = true, grind = true}      -- types that are no quest step

local M = {}
NS.MapLine = M

local holder, pins, lines = nil, {}, {}
local drawn = 0
local hooked = false

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
    return nil
end

local function number(v) return type(v) == "number" and v == v and v or nil end

local function UI() return NS.UI or {} end

-- ------------------------------------------------------------------ OpenMap
local function openMap()
    local api = rawget(_G, "OpenMapAPI")
    if type(api) == "table" and api.major == 1 and call(api.IsStitched) == true
        and type(api.WorldFromMap) == "function" and type(api.MapFromWorld) == "function" then
        return api
    end
end

-- Point (x, y in 0..1 of map `from`) on the shown map: itself, or through OpenMap's stitched map (then it may lie
-- outside 0..1 where the neighbouring art is drawn).
local function project(from, x, y, shown)
    if from == shown then return x, y end
    local api = openMap()
    if not api then return nil end
    local u, v = call(api.WorldFromMap, from, x, y)
    u, v = number(u), number(v)
    if not u or not v then return nil end
    local px, py = call(api.MapFromWorld, shown, u, v)
    px, py = number(px), number(py)
    if not px or not py or math.abs(px) > 50 or math.abs(py) > 50 then return nil end
    return px, py
end

-- Zoom of the canvas: the map's own, else its scroll container's (OpenMap zooms the same canvas).
local function canvasScale(map)
    local scale = number(call(map.GetCanvasScale, map))
    if not scale then
        local container = map.ScrollContainer
        scale = container and number(call(container.GetCanvasScale, container))
    end
    return scale and scale > 0 and scale or 1
end

-- ------------------------------------------------------------------ frames
local function showTip(pin)
    local tip = _G.GameTooltip
    local members = pin.steps
    if not members or not tip then return end
    if #members == 1 then return UI().StepTooltip(pin, members[1]) end
    tip:SetOwner(pin, "ANCHOR_RIGHT")
    for _, m in ipairs(members) do
        tip:AddLine((m.symbol and "" or m.n .. ". ") .. UI().EntryTitle(m), Theme.PaletteColor("text"))
    end
    tip:Show()
end

local function onClick(pin)
    local first = pin.steps and pin.steps[1]
    if not first then return end
    local step = first.step
    if step.quest and not first.way and type(IsShiftKeyDown) == "function" and IsShiftKeyDown() then
        return UI().InsertQuestLink(step.quest)
    end
    UI().StepWaypoint(first)
    if UI().FocusStep then UI().FocusStep(first) end
end

-- Pins are plain frames that take the mouse with OnEnter and OnLeave only: the gamepad interface treats a Button or a
-- frame with an OnMouseDown/OnMouseUp script on the map canvas as its own and reads that script back, which taints the
-- map. A left click is a GLOBAL_MOUSE_DOWN and GLOBAL_MOUSE_UP over the same pin; the right button passes to the map.
local hovered, pressed
local mouse = CreateFrame("Frame")
mouse:SetScript("OnEvent", function(_, event, button)
    if button ~= "LeftButton" then return end
    if event == "GLOBAL_MOUSE_DOWN" then
        pressed = hovered
    elseif pressed and pressed == hovered and pressed:IsShown() then
        local pin = pressed
        pressed = nil
        onClick(pin)
    else
        pressed = nil
    end
end)
M.PinMouse = mouse

local function listenMouse(on)
    if on == mouse.listening then return end
    mouse.listening = on
    local fn = on and mouse.RegisterEvent or mouse.UnregisterEvent
    pcall(fn, mouse, "GLOBAL_MOUSE_DOWN")
    pcall(fn, mouse, "GLOBAL_MOUSE_UP")
end

local function passRightButton(pin)
    if pin.passSet or (InCombatLockdown and InCombatLockdown()) then return end
    if pin.SetPassThroughButtons then pcall(pin.SetPassThroughButtons, pin, "RightButton") end
    pin.passSet = true
end

local function newPin(index)
    local pin = CreateFrame("Frame", nil, holder)
    pin:EnableMouse(true)
    pin.ring = pin:CreateTexture(nil, "ARTWORK")
    pin.ring:SetAllPoints()
    call(pin.ring.SetAtlas, pin.ring, "WhiteCircle-RaidBlips")
    Theme.Tint(pin.ring, "SetVertexColor", "gold")
    pin.dot = pin:CreateTexture(nil, "OVERLAY")
    pin.dot:SetPoint("TOPLEFT", pin, "TOPLEFT", 1, -1); pin.dot:SetPoint("BOTTOMRIGHT", pin, "BOTTOMRIGHT", -1, 1)
    call(pin.dot.SetAtlas, pin.dot, "WhiteCircle-RaidBlips")
    pin.label = K.Text(pin, "", "overline", "goldText")
    pin.label:SetPoint("CENTER", pin, "CENTER", 0, 0); pin.label:SetJustifyH("CENTER")
    pin.symbol = pin:CreateTexture(nil, "OVERLAY", nil, 1); pin.symbol:SetSize(GLYPH, GLYPH)
    pin:SetScript("OnEnter", function(self) hovered = self; showTip(self) end)
    pin:SetScript("OnLeave", function(self)
        if hovered == self then hovered = nil end
        UI().HideTooltip()
    end)
    passRightButton(pin)
    pins[index] = pin
    return pin
end

local function newLine(index)
    local line = holder:CreateLine()
    lines[index] = line
    return line
end

local function ensureHolder(canvas)
    if not holder then
        holder = CreateFrame("Frame", nil, canvas)
    elseif holder:GetParent() ~= canvas then
        holder:SetParent(canvas)
    end
    holder:SetAllPoints(canvas)
    listenMouse(true)
    -- Over OpenMap's stitched art, else it would hide the points.
    local api = openMap()
    local top = api and call(api.ArtTopLevel)
    local level = number(top) and top + 2 or (canvas:GetFrameLevel() + 2)
    if holder:GetFrameLevel() < level then holder:SetFrameLevel(level) end
    holder:Show()
end

local function hide()
    drawn = 0
    hovered, pressed = nil, nil
    listenMouse(false)
    if not holder then return end
    for _, pin in ipairs(pins) do pin:Hide() end
    for _, line in ipairs(lines) do line:Hide() end
    holder:Hide()
end

-- ------------------------------------------------------------------ drawing
-- Entries of the path that lie on the shown map, with their position (0..1 of the canvas), in path order: the transport to
-- the first step (way) and every step at its own place. `gap` marks one that follows another map: no line runs across it.
-- `symbol` = the type shown instead of the number.
local function collect(shown, data)
    local items, count, gap = {}, 0, false
    local function place(site)
        local zone = data.zones[site.zone]
        if zone and zone.m and site.zx and site.zy then return project(zone.m, site.zx / 100, site.zy / 100, shown) end
    end
    for n, step in ipairs(Q.Steps()) do
        if n == 1 and step.lead then                    -- the way starts with a flight, a ship or the hearthstone
            local x, y
            local site = NS.View.Way(step)
            if site then x, y = place(site) end
            if x then items[1] = {step = step, way = true, n = n, x = x, y = y, symbol = NS.View.WayType(step)} end
            gap = true                                  -- no line runs along a flight
        end
        local site = NS.View.Place(step)
        if site then
            count = count + 1
            if count > MAX_POINTS then break end
            local x, y = place(site)
            if x then
                local kind = NS.View.Type(step)
                items[#items + 1] = {step = step, n = n, x = x, y = y, gap = gap, symbol = OWN_SYMBOL[kind] and kind or nil}
                gap = false
            else
                gap = true
            end
        end
    end
    return items
end

-- Pins closer than MERGE screen pixels share one cluster (the first one's position).
local function cluster(items, w, h, scale)
    local groups = {}
    local reach = (MERGE / scale) ^ 2
    for _, item in ipairs(items) do
        for _, g in ipairs(groups) do
            local dx, dy = (item.x - g.x) * w, (item.y - g.y) * h
            if dx * dx + dy * dy < reach then item.group = g; break end
        end
        if not item.group then
            item.group = {x = item.x, y = item.y, steps = {}}
            groups[#groups + 1] = item.group
        end
        local g = item.group
        g.steps[#g.steps + 1] = item
    end
    return groups
end

local function refresh()
    local map = _G.WorldMapFrame
    if type(map) ~= "table" or not map:IsShown() then return end   -- closed: nothing to compute
    if not Q.db or Q.db.ui.mapLineShown == false or Q.status ~= "ready" then return hide() end
    if A.Combat() then return end                                  -- frames are not created in combat; the next tick draws
    local canvas = call(map.GetCanvas, map)
    local shown = number(call(map.GetMapID, map))
    local w, h = canvas and number(call(canvas.GetWidth, canvas)), canvas and number(call(canvas.GetHeight, canvas))
    if not shown or not w or not h or w <= 0 or h <= 0 then return hide() end
    local data = Q.Data()
    if not data then return hide() end
    ensureHolder(canvas)
    local scale = canvasScale(map)
    local pinScale = 1 / scale

    -- the line starts at the player when he is on (or, on OpenMap, next to) the shown map
    local playerX, playerY
    local mapID, px, py = A.Position()
    if mapID and px then playerX, playerY = project(mapID, px, py, shown) end

    local current = Q.Current()
    local items = collect(shown, data)
    local groups = cluster(items, w, h, scale)

    for index, g in ipairs(groups) do
        local pin = pins[index] or newPin(index)
        local first, last, symbol
        local isCurrent = false
        for _, member in ipairs(g.steps) do
            if member.symbol then symbol = symbol or member.symbol
            else first, last = math.min(first or member.n, member.n), math.max(last or member.n, member.n) end
            if member.step == current and (member.way or not current.lead) then isCurrent = true end
        end
        -- a transport or the kills for a level: the symbol, in front of the number when a quest step is there too
        local label = not first and "" or first == last and tostring(first) or (first .. "–" .. last)
        local wide = first and (first == last and PIN or math.max(PIN, #(first .. "" .. last) * 6 + 8)) or 0
        pin:SetScale(pinScale)
        pin:SetSize(symbol and wide + GLYPH + 4 or wide, symbol and PIN + 2 or PIN)
        pin.symbol:SetShown(symbol ~= nil)
        if symbol then
            NS.View.SetGlyph(pin.symbol, symbol, isCurrent and "primaryText" or "goldText")
            pin.symbol:ClearAllPoints()
            pin.symbol:SetPoint("CENTER", pin, "CENTER", -wide / 2, 0)
        end
        pin.label:ClearAllPoints(); pin.label:SetPoint("CENTER", pin, "CENTER", symbol and first and (GLYPH + 2) / 2 or 0, 0)
        Theme.Tint(pin.dot, "SetVertexColor", isCurrent and "gold" or "panel")
        Theme.Tint(pin.label, "SetTextColor", isCurrent and "primaryText" or "goldText")
        pin.label:SetText(label)                                -- a symbol alone has no number
        pin.steps = g.steps
        pin:ClearAllPoints()
        -- offsets count in the pin's own (scaled) units
        pin:SetPoint("CENTER", holder, "TOPLEFT", g.x * w * scale, -g.y * h * scale)
        passRightButton(pin)
        pin:Show()
    end
    for i = #groups + 1, #pins do pins[i]:Hide() end

    -- the line: player -> current step in gold, later segments dimmer; none inside a cluster or across another map
    local segments = 0
    local prevX, prevY, prevGroup = playerX, playerY, nil
    for _, item in ipairs(items) do
        if item.gap then prevX, prevY, prevGroup = nil, nil, nil end
        local g = item.group
        if prevX and g ~= prevGroup then
            segments = segments + 1
            local line = lines[segments] or newLine(segments)
            local toCurrent = prevGroup == nil and item.step == current
            line:SetThickness(THICKNESS * pinScale)
            line:SetColorTexture(Theme.PaletteColor(toCurrent and "gold" or "goldDim", toCurrent and 0.75 or 0.5))
            line:SetStartPoint("TOPLEFT", holder, prevX * w, -prevY * h)
            line:SetEndPoint("TOPLEFT", holder, g.x * w, -g.y * h)
            line:Show()
        end
        prevX, prevY, prevGroup = g.x, g.y, g
    end
    for i = segments + 1, #lines do lines[i]:Hide() end
    drawn = #groups
end

function M.Refresh() return refresh() end
function M.Drawn() return drawn end

-- ------------------------------------------------------------------ triggers
Q.OnChange(function() refresh() end)

local driver = CreateFrame("Frame")
local waited = 0
driver:SetScript("OnUpdate", function(_, elapsed)
    waited = waited + elapsed
    local map = _G.WorldMapFrame
    if type(map) ~= "table" then return end     -- the map may load later
    if not hooked and type(map.HookScript) == "function" and not A.Combat() then
        hooked = true
        map:HookScript("OnShow", function() refresh() end)
        -- zooming changes the canvas scale: pins and line follow at once
        if type(hooksecurefunc) == "function" and type(map.OnCanvasScaleChanged) == "function" then
            hooksecurefunc(map, "OnCanvasScaleChanged", function() refresh() end)
        end
    end
    if waited < TICK or not map:IsShown() then return end
    waited = 0
    refresh()
end)
