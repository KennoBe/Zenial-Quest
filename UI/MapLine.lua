local _, NS = ...
-- Path line on the world map: numbered points for the next steps and a red line through them, starting at the
-- player. Own frames on the map canvas (as in probe ZQ-P06); no Blizzard map frame, pin or tracker is changed.
-- Nothing is computed while the map is closed (its canvas has size 0 then). On OpenMap's stitched map, points of
-- neighbouring zones are placed through OpenMapAPI, above its art (same approach as the Community map pins).
local Q, A, T = NS.Quest, NS.Adapter, NS.Texts
local Theme = NS.Theme

local MAX_POINTS = 10
local TICK = 0.25               -- seconds between two looks at the open map (map change, resize, player moved)
local SIZE, SIZE_CURRENT = 18, 26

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

local function color(key, r, g, b)
    if Theme and Theme.PaletteColor then return Theme.PaletteColor(key) end
    return r, g, b, 1
end

local function number(v) return type(v) == "number" and v == v and v or nil end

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

-- ------------------------------------------------------------------ frames
local function showTip(pin)
    local step = pin.step
    if not step or not GameTooltip then return end
    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
    GameTooltip:AddLine(T.StepTitle(step), 1, 1, 1)
    local detail = T.StepDetail(step)
    if detail then GameTooltip:AddLine(detail, .75, .75, .75) end
    GameTooltip:Show()
end

local function newPin(index)
    local pin = CreateFrame("Frame", nil, holder)
    pin:EnableMouse(true)
    pin.dot = pin:CreateTexture(nil, "ARTWORK")
    pin.dot:SetAllPoints()
    pin.dot:SetAtlas("WhiteCircle-RaidBlips")
    pin.label = pin:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pin.label:SetPoint("CENTER")
    pin:SetScript("OnEnter", showTip)
    pin:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    pins[index] = pin
    return pin
end

local function newLine(index)
    local line = holder:CreateLine()
    line:SetThickness(3)
    line:SetColorTexture(color("danger", .9, .33, .29))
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
    -- Over OpenMap's stitched art, else it would hide the points.
    local api = openMap()
    local top = api and call(api.ArtTopLevel)
    local level = number(top) and top + 2 or (canvas:GetFrameLevel() + 2)
    if holder:GetFrameLevel() < level then holder:SetFrameLevel(level) end
    holder:Show()
end

local function hide()
    drawn = 0
    if not holder then return end
    for _, pin in ipairs(pins) do pin:Hide() end
    for _, line in ipairs(lines) do line:Hide() end
    holder:Hide()
end

-- ------------------------------------------------------------------ drawing
local function place(frame, x, y, w, h)
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", holder, "TOPLEFT", x * w, -y * h)
end

local function refresh()
    local map = _G.WorldMapFrame
    if type(map) ~= "table" or not map:IsShown() then return end   -- closed: nothing to compute
    if not Q.db or Q.db.ui.mapLineShown == false or Q.status ~= "ready" then return hide() end
    if A.Combat() then return end                                  -- frames are not touched in combat; the next tick draws
    local canvas = call(map.GetCanvas, map)
    local shown = number(call(map.GetMapID, map))
    local w, h = canvas and number(call(canvas.GetWidth, canvas)), canvas and number(call(canvas.GetHeight, canvas))
    if not shown or not w or not h or w <= 0 or h <= 0 then return hide() end
    local data = Q.Data()
    if not data then return hide() end
    ensureHolder(canvas)

    -- the line starts at the player when he is on (or, on OpenMap, next to) the shown map
    local prevX, prevY
    local mapID, px, py = A.Position()
    if mapID and px then prevX, prevY = project(mapID, px, py, shown) end

    local current = Q.Current()
    local count, segments, index = 0, 0, 0
    for _, step in ipairs(Q.Steps()) do
        local site = step.site
        if site then
            count = count + 1
            if count > MAX_POINTS then break end
            local zone = data.zones[site.zone]
            local x, y
            if zone and zone.m then x, y = project(zone.m, site.zx / 100, site.zy / 100, shown) end
            if x then
                index = index + 1
                local pin = pins[index] or newPin(index)
                local isCurrent = step == current
                local size = isCurrent and SIZE_CURRENT or SIZE
                pin:SetSize(size, size)
                pin.dot:SetVertexColor(color(isCurrent and "gold" or "danger", .9, .33, .29))
                pin.label:SetText(count)
                pin.step = step
                place(pin, x, y, w, h)
                pin:Show()
                if prevX then
                    segments = segments + 1
                    local line = lines[segments] or newLine(segments)
                    line:SetStartPoint("TOPLEFT", holder, prevX * w, -prevY * h)
                    line:SetEndPoint("TOPLEFT", holder, x * w, -y * h)
                    line:Show()
                end
                prevX, prevY = x, y
            else
                prevX, prevY = nil, nil     -- no line across a step that is not on this map
            end
        end
    end
    for i = index + 1, #pins do pins[i]:Hide() end
    for i = segments + 1, #lines do lines[i]:Hide() end
    drawn = index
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
    if not hooked and type(map.HookScript) == "function" then
        hooked = true
        map:HookScript("OnShow", function() refresh() end)
    end
    if waited < TICK or not map:IsShown() then return end
    waited = 0
    refresh()
end)
