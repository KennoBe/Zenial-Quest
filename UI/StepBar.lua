local _, NS = ...
-- The step bar: a small movable panel with the current step (icon, title, distance, arrow), one line for what comes
-- before it (flight, hearthstone, grind), the next three steps and three buttons. It only reads NS.Quest; the
-- Blizzard quest tracker is not touched.
local Q, L, Tx, A = NS.Quest, NS.Labels, NS.Texts, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI

local WIDTH, NEXT = 310, 3
local TICK = 0.25               -- distance and arrow: a few times per second, not every frame
local ICON_OF_UNIT = {kill = "pvp", item = "craft", object = "search", use = "star", explore = "pin"}

local bar                       -- built on the first change

local function iconOf(step)
    if step.kind == "A" then return "plus" end
    if step.kind == "T" then return "check" end
    return ICON_OF_UNIT[step.task and step.task.unit] or "star"
end

-- Yards and bearing (0 = north, counter-clockwise) from the player to the site of a step, nil when unknown.
local function toSite(step)
    local site, route = step.site, Q.route
    if not (site and site.x and route and route.world) then return nil end
    local mapID, x, y = A.Position()
    if not (mapID and x) then return nil end
    local world = route.world
    local zone = world:MapZone(mapID)
    if not zone then return nil end
    local px, py = world:WorldPos(zone, x * 100, y * 100)
    if not px then return nil end
    local dx, dy = site.x - px, site.y - py
    return math.sqrt(dx * dx + dy * dy), math.atan2(dy, dx)
end

local function savePosition(frame)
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
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 360, 40)        -- right of the middle, never the top left
    end
end

local function waypoint()
    local step = Q.Current()
    local site = step and step.site
    local data = Q.Data()
    local map = site and data and A.MapOfZone(data, site.zone)
    if map and site.zx and site.zy then A.SetWaypoint(map, site.zx / 100, site.zy / 100) end
end

local function build()
    local frame = CreateFrame("Frame", "ZenialQuestStepBar", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar = frame
    frame:SetSize(WIDTH, 120)
    frame:SetFrameStrata("MEDIUM"); frame:SetMovable(true); frame:SetClampedToScreen(true)
    frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
    Th.Panel(frame, "surface")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePosition(self) end)
    placeFrame(frame)

    frame.event = K.Text(frame, "", "caption", "dim")
    frame.event:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -9); frame.event:SetWidth(WIDTH - 100)
    frame.event:SetHeight(14); frame.event:SetWordWrap(false); frame.event:SetJustifyH("LEFT")

    frame.waypoint = K.IconButton(frame, "pin", 22, waypoint, L.waypoint)
    frame.skip = K.IconButton(frame, "close", 22, function()
        local step = Q.Current()
        if step then Q.SkipStep(step.key) end
    end, L.skip)
    frame.path = K.IconButton(frame, "quests", 22, function() UI.TogglePath() end, L.openPath)
    frame.path:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -4)
    frame.skip:SetPoint("RIGHT", frame.path, "LEFT", -2, 0)
    frame.waypoint:SetPoint("RIGHT", frame.skip, "LEFT", -2, 0)

    frame.icon = K.Icon(frame, "plus", 26, "gold")
    frame.icon:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -30)
    frame.title = K.Text(frame, "", "body", "text")
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", 46, -28); frame.title:SetWidth(WIDTH - 46 - 76)
    frame.title:SetHeight(16); frame.title:SetWordWrap(false); frame.title:SetJustifyH("LEFT")
    frame.detail = K.Text(frame, "", "caption", "dim")
    frame.detail:SetPoint("TOPLEFT", frame, "TOPLEFT", 46, -46); frame.detail:SetWidth(WIDTH - 46 - 76)
    frame.detail:SetHeight(14); frame.detail:SetWordWrap(false); frame.detail:SetJustifyH("LEFT")

    frame.arrow = K.Icon(frame, "chevronRight", 24, "gold")
    frame.arrow:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -26, -30)
    frame.distance = K.Text(frame, "", "caption", "textSoft")
    frame.distance:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -56); frame.distance:SetWidth(70)
    frame.distance:SetHeight(14); frame.distance:SetJustifyH("RIGHT")

    frame.rows = {}
    for i = 1, NEXT do
        local row = K.Text(frame, "", "caption", "muted")
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -62 - (i - 1) * 14); row:SetWidth(WIDTH - 100)
        row:SetHeight(14); row:SetWordWrap(false); row:SetJustifyH("LEFT")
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

local function showStatus(frame, text)
    frame.step = nil
    frame.event:SetText("")
    frame.title:SetText(text); frame.detail:SetText("")
    frame.icon:Hide(); frame.arrow:Hide(); frame.distance:SetText("")
    for _, row in ipairs(frame.rows) do row:SetText("") end
    frame.waypoint:Hide(); frame.skip:Hide()
    frame:SetHeight(64)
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
    local key = STATUS_TEXT[Q.status]
    if key then return showStatus(frame, L[key]) end
    local step = Q.Current()
    if not step then return showStatus(frame, L.done) end

    frame.step = step
    frame.icon:Show(); frame.waypoint:Show(); frame.skip:Show()
    Th.SetIcon(frame.icon, iconOf(step), "gold")
    frame.title:SetText(Tx.StepTitle(step))
    frame.detail:SetText(Tx.StepDetail(step) or "")
    local line = ""
    for _, ev in ipairs(step.before or {}) do
        local text = Tx.EventText(ev)
        if text then line = text; break end
    end
    frame.event:SetText(line)
    local steps = Q.Steps()
    local count = 0
    for i, row in ipairs(frame.rows) do
        local next = steps[i + 1]
        row:SetText(next and (i + 1) .. ". " .. Tx.StepTitle(next) or "")
        if next then count = count + 1 end
    end
    frame:SetHeight(66 + count * 14 + (count > 0 and 6 or 0))
    UI.UpdateStepBarArrow()
end

Q.OnChange(function() UI.RefreshStepBar() end)
