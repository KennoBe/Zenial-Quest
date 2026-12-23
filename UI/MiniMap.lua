local _, NS = ...
-- Path on the minimap: small dots for the next steps and a thin line from the player through them, as on the world
-- map but only the next MAX_STEPS steps that lie inside the minimap. The current step is the only one that is kept
-- on the edge when it lies outside. Own plain frames on the Minimap (no mouse, no scripts besides the driver); no
-- Blizzard frame, pin or tracker is changed and no event of the CallbackEvent list is registered.
-- The player is always in the centre, so only distance and bearing of a step matter: they come from UI.Arrow.Locate
-- (world yards, 0 = north, counter-clockwise). The picture follows a rotating minimap (CVar rotateMinimap), the
-- zoom (view radius in yards) and the shape (GetMinimapShape, "SQUARE" or round). Nothing is drawn again until
-- the position, the facing, the zoom, the size or the steps change; the check itself runs 10 times per second.
local Q, A = NS.Quest, NS.Adapter
local Theme = NS.Theme

local MAX_STEPS = 5
local TICK = 0.1                -- seconds between two looks
local DOT, DOT_CURRENT = 7, 10  -- dot sizes
local THICKNESS = 1.5
local MARGIN = 2                -- the clamped dot keeps this far from the edge

-- Width of the view in yards by zoom level 0..5 (diameter), outdoors and indoors. The client's own radius
-- (C_Minimap.GetViewRadius) is preferred where it exists.
local OUTDOOR = {[0] = 466 + 2 / 3, 400, 333 + 1 / 3, 266 + 2 / 3, 200, 133 + 1 / 3}
local INDOOR = {[0] = 300, 240, 180, 120, 80, 50}

local M = {}
NS.MiniMap = M

local holder, dots, lines = nil, {}, {}
local shown = 0                  -- dots visible now
local version = 0                -- raised by every change of the path
local lastKey                    -- what the last picture was drawn for
local waited = 0

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
    return nil
end

local function number(v) return type(v) == "number" and v == v and v or nil end

-- ------------------------------------------------------------------ position math (pure)
-- Screen offset (pixels from the centre, x right, y up) of a step at `distance` yards in direction `bearing`
-- (0 = north, counter-clockwise) for a player facing `facing` (nil: the minimap does not rotate, north is up).
-- `perYard` is pixels per yard, `half` half the width of the minimap, `square` its shape. Returns x, y and whether the
-- point lies inside the minimap; outside it the point is moved onto the edge along the same direction.
function M.ToMinimap(distance, bearing, facing, perYard, half, square)
    local r = bearing - (facing or 0)
    local reach = distance * perYard
    local x, y = -math.sin(r) * reach, math.cos(r) * reach
    local size = square and math.max(math.abs(x), math.abs(y)) or math.sqrt(x * x + y * y)
    if size <= half then return x, y, true end
    local k = half / size
    return x * k, y * k, false
end

-- Width of the view in yards: the client's radius where it knows one, else the table of the zoom level.
function M.ViewDiameter(zoom, indoors)
    local api = rawget(_G, "C_Minimap")
    local radius = type(api) == "table" and number(call(api.GetViewRadius))
    if radius and radius > 0 then return radius * 2 end
    local list = indoors and INDOOR or OUTDOOR
    zoom = math.max(0, math.min(5, math.floor(number(zoom) or 0)))
    return list[zoom]
end

local function isSquare()
    return call(rawget(_G, "GetMinimapShape")) == "SQUARE"
end

local function isRotating()
    return call(rawget(_G, "GetCVar"), "rotateMinimap") == "1"
end

local function indoors()
    return call(rawget(_G, "IsIndoors")) == true
end

-- ------------------------------------------------------------------ frames
local function newDot(index)
    local dot = CreateFrame("Frame", nil, holder)
    dot:EnableMouse(false)
    dot.ring = dot:CreateTexture(nil, "ARTWORK")
    dot.ring:SetAllPoints()
    call(dot.ring.SetAtlas, dot.ring, "WhiteCircle-RaidBlips")
    dot.core = dot:CreateTexture(nil, "OVERLAY")
    dot.core:SetPoint("TOPLEFT", dot, "TOPLEFT", 1, -1); dot.core:SetPoint("BOTTOMRIGHT", dot, "BOTTOMRIGHT", -1, 1)
    call(dot.core.SetAtlas, dot.core, "WhiteCircle-RaidBlips")
    dots[index] = dot
    return dot
end

local function newLine(index)
    if type(holder.CreateLine) ~= "function" then return nil end
    local line = holder:CreateLine()
    lines[index] = line
    return line
end

local function ensureHolder(minimap)
    if not holder then
        holder = CreateFrame("Frame", nil, minimap)
        holder:EnableMouse(false)
        holder:SetAllPoints(minimap)
    end
    local level = (call(minimap.GetFrameLevel, minimap) or 1) + 3
    if (call(holder.GetFrameLevel, holder) or 0) < level then holder:SetFrameLevel(level) end
    holder:Show()
end

local function hide()
    shown = 0
    lastKey = nil
    if not holder then return end
    for _, dot in ipairs(dots) do dot:Hide() end
    for _, line in ipairs(lines) do line:Hide() end
    holder:Hide()
end

-- ------------------------------------------------------------------ drawing
local function enabled()
    return Q.db and Q.db.ui.miniMapShown ~= false and Q.status == "ready"
end

local function locate(step)
    local arrow = (NS.UI or {}).Arrow
    if not (arrow and arrow.Locate) then return nil end
    return arrow.Locate(step)
end

local function refresh(force)
    local minimap = rawget(_G, "Minimap")
    if type(minimap) ~= "table" or not enabled() then return hide() end
    if not call(minimap.IsShown, minimap) then return hide() end
    local width, height = number(call(minimap.GetWidth, minimap)), number(call(minimap.GetHeight, minimap))
    if not width or not height or width <= 0 or height <= 0 then return hide() end
    if not Q.Current() then return hide() end

    local mapID, px, py = A.Position()
    local facing = isRotating() and A.Facing() or nil
    local zoom = number(call(minimap.GetZoom, minimap)) or 0
    local square, inside = isSquare(), indoors()
    local diameter = M.ViewDiameter(zoom, inside)
    local size = math.min(width, height)
    local key = table.concat({tostring(mapID), string.format("%.4f", px or -1), string.format("%.4f", py or -1),
        facing and string.format("%.2f", facing) or "-", tostring(zoom), tostring(diameter), tostring(square),
        string.format("%.1f", size), version}, "|")
    if key == lastKey and not force then return end
    if not px then return hide() end                  -- position unknown: nothing to point from
    if A.Combat() and not holder then return end      -- frames are not created in combat; the next tick draws
    lastKey = key

    local perYard = size / diameter
    local half = size / 2 - MARGIN
    local current = Q.Current()

    -- the next steps: offset on the minimap; a step on another continent or without a site breaks the chain
    local nodes, counted, chain = {}, 0, true
    for _, step in ipairs(Q.Steps()) do
        if step.site or step.lead then
            counted = counted + 1
            if counted > MAX_STEPS then break end
            local distance, bearing = locate(step)
            if distance then
                local x, y, within = M.ToMinimap(distance, bearing, facing, perYard, half, square)
                local isCurrent = step == current
                if within or isCurrent then
                    nodes[#nodes + 1] = {x = x, y = y, current = isCurrent, within = within, joined = chain}
                    chain = within and not step.lead or false      -- no line runs along a flight
                else
                    chain = false
                end
            else
                chain = false
            end
        end
    end

    ensureHolder(minimap)
    for index, node in ipairs(nodes) do
        local dot = dots[index] or newDot(index)
        local isCurrent = node.current
        local px2 = isCurrent and DOT_CURRENT or DOT
        dot:SetSize(px2, px2)
        Theme.Tint(dot.ring, "SetVertexColor", "gold")
        Theme.Tint(dot.core, "SetVertexColor", isCurrent and "gold" or "panel")
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", holder, "CENTER", node.x, node.y)
        dot:Show()
    end
    for i = #nodes + 1, #dots do dots[i]:Hide() end

    -- line: player -> first node, then from node to node while the earlier one lies inside
    local segments = 0
    local prevX, prevY = 0, 0
    for _, node in ipairs(nodes) do
        if node.joined then
            local line = lines[segments + 1] or newLine(segments + 1)
            if line then
                segments = segments + 1
                line:SetThickness(THICKNESS)
                line:SetColorTexture(Theme.PaletteColor(node.current and "gold" or "goldDim", node.current and 0.75 or 0.5))
                line:SetStartPoint("CENTER", holder, prevX, prevY)
                line:SetEndPoint("CENTER", holder, node.x, node.y)
                line:Show()
            end
        end
        prevX, prevY = node.x, node.y
    end
    for i = segments + 1, #lines do lines[i]:Hide() end
    shown = #nodes
end

function M.Refresh() return refresh(true) end
function M.Drawn() return shown end

-- ------------------------------------------------------------------ triggers
Q.OnChange(function() version = version + 1; refresh(true) end)

local driver = CreateFrame("Frame")
driver:SetScript("OnUpdate", function(_, elapsed)
    waited = waited + elapsed
    if waited < TICK then return end
    waited = 0
    refresh(false)
end)
