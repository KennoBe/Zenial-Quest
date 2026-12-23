local _, NS = ...
-- The navigation arrow: a small free arrow on the screen with the distance to the current step, and a second arrow
-- over the NPC's nameplate once the NPC is in sight. It only reads NS.Quest and never touches Blizzard frames; the
-- nameplate is only an anchor, nothing on it is changed. UI.Arrow.Locate is shared with the step window.
local Q, L, A = NS.Quest, NS.Labels, NS.Adapter
local Th, K = NS.Theme, NS.Kit
local UI = NS.UI or {}
NS.UI = UI
local Arrow = {}
UI.Arrow = Arrow

local TEXTURE = "Interface\\AddOns\\ZenialQuest\\Media\\Arrow.tga"
local TEXTURE_HERE = "Interface\\AddOns\\ZenialQuest\\Media\\ArrowHere.tga"
local ARROW_SIZE, NPC_SIZE = 48, 28
local HERE_YARDS, LEAVE_YARDS = 8, 10    -- the second one keeps the "here" state from flickering at the border
local AHEAD = math.pi / 6                -- within 30 degrees of the way we look: full gold
local TICK, TEXT_TICK = 0.05, 0.25       -- rotation 20 times per second, the distance text 4 times
local BOB, BOB_SPEED = 3, 5              -- pixels and radians per second: the only animation
local DEFAULT_Y = 220

local frame, npcFrame                    -- built on the first change
local state = "hidden"                   -- "hidden" | "ahead" | "off" | "here"
local distance, bearing = nil, nil       -- of the current step, from the last tick
local plateUnit, plateGuid               -- the nameplate unit the NPC arrow hangs on
local wantedNpc                          -- npc id of the current step, nil without one
local stepIndex = 1
local goalName                           -- defined below build()
local ratio                              -- goldDim against gold per channel, for the tint of an arrow off the way

local function tr(de, en) return NS.Text(de, en) end

local function cfg()
    local ui = Q.db.ui
    if type(ui.arrow) ~= "table" then ui.arrow = {} end
    return ui.arrow
end

-- ------------------------------------------------------------------ position math (shared)
-- Arrow.Locate: yards and bearing (0 = north, counter-clockwise like GetPlayerFacing) from the player to a place; nil
-- when the position, the site or the continent is unknown, or when the two are on different continents (the travel
-- step names the way over).
-- An objective with several places (a creature or item over a whole area): the planner picked one place from where it
-- expected the player to come from. Once the player is on the continent, the nearest place counts instead; a switch
-- needs a clearly nearer place, so the target does not flip between two places at the same distance.
local SWITCH_RATIO, SWITCH_YARDS = 0.8, 40
local function nearestSite(step, world, px, py, continent)
    local task, site = step.task, step.site
    if step.kind ~= "O" or type(task) ~= "table" or type(task.sites) ~= "table" or #task.sites < 2 then return site end
    local function dist(s) local dx, dy = s.x - px, s.y - py; return math.sqrt(dx * dx + dy * dy) end
    local best, bestD
    for _, sid in ipairs(task.sites) do
        local s = world.sites and world.sites[sid]
        if s and s.x and s.y and world:Continent(s.zone) == continent then
            local d = dist(s)
            if not bestD or d < bestD then best, bestD = s, d end
        end
    end
    if not best or best == site then return site end
    if site and site.x and site.y and world:Continent(site.zone) == continent then
        local cur = dist(site)
        if not (bestD < cur * SWITCH_RATIO and cur - bestD > SWITCH_YARDS) then return site end
    end
    return best
end

-- Yards and bearing to the place of a step, or with `way` to where the transport before it starts (flight master, harbour).
function Arrow.Locate(step, way)
    local site, route
    if way then site = NS.View.Way(step) else site = NS.View.Place(step) end
    route = Q.route
    if not (site and site.x and site.y and route and route.world) then return nil end
    local mapID, x, y = A.Position()
    if not (mapID and x) then return nil end
    local world = route.world
    local px, py, continent = world:PosOnMap(mapID, x, y)
    if not px then return nil end
    -- only the current step moves to the place at hand: the later ones are planned from other places
    local near = not way and not step.lead and step == Q.Current() and nearestSite(step, world, px, py, continent) or site
    if near ~= site then                                   -- the step now leads to the nearer place: map and window follow
        step.site, site = near, near
        if NS.MapLine and NS.MapLine.Refresh then pcall(NS.MapLine.Refresh) end
    end
    local target = world:Continent(site.zone)
    if target == nil or continent == nil or target ~= continent then return nil end
    local dx, dy = site.x - px, site.y - py
    return math.sqrt(dx * dx + dy * dy), math.atan2(dy, dx)
end

-- ------------------------------------------------------------------ what the step is about
-- Creature id of a guid ("Creature-0-x-x-x-<npcId>-<spawn>"), nil for anything else (or a value that is withheld).
local function npcOfGuid(guid)
    if type(_G.issecretvalue) == "function" and _G.issecretvalue(guid) then return nil end
    if type(guid) ~= "string" then return nil end
    return tonumber(string.match(guid, "^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
end

-- The NPC of a step: whom it is accepted from or turned in to, or the creature of an objective.
local function npcOfStep(step)
    if step and step.lead then return nil end                -- first the way there
    local who = step and step.site and step.site.who
    if type(who) == "table" and who[1] == "n" then return who[2] end
    local target = step and step.task and step.task.target
    if type(target) == "table" and target[1] == "n" then return target[2] end
    return nil
end

local function inInstance()
    if type(_G.IsInInstance) ~= "function" then return false end
    local inside = _G.IsInInstance()
    return inside == true or inside == 1
end

local function enabled()
    return Q.db and Q.db.ui.arrowShown ~= false and Q.status == "ready" and not inInstance()
end

-- ------------------------------------------------------------------ nameplate arrow
local function bobOf(now) return math.sin(now * BOB_SPEED) * BOB end

local function hideNpcArrow()
    plateUnit, plateGuid = nil, nil
    if npcFrame then npcFrame:Hide() end
end

local function buildNpcFrame()
    local f = CreateFrame("Frame", "ZenialQuestNpcArrow", UIParent)
    f:SetSize(NPC_SIZE, NPC_SIZE)
    f:SetFrameStrata("HIGH")
    f:EnableMouse(false)
    f.texture = f:CreateTexture(nil, "OVERLAY")
    f.texture:SetAllPoints()
    f.texture:SetTexture(TEXTURE_HERE)
    f.since = 0
    f:SetScript("OnUpdate", function(self, elapsed)
        self.since = self.since + elapsed
        if self.since < TICK then return end
        self.since = 0
        if self.plate then
            self:ClearAllPoints()
            self:SetPoint("BOTTOM", self.plate, "TOP", 0, 6 + bobOf(A.Now()))
        end
    end)
    f:Hide()
    return f
end

-- Hangs the arrow above the plate of `unit`; false when the plate cannot be found or anchoring fails.
local function showOnPlate(unit)
    local api = _G.C_NamePlate
    if type(api) ~= "table" or type(api.GetNamePlateForUnit) ~= "function" then return false end
    local ok, plate = pcall(api.GetNamePlateForUnit, unit)
    if not ok or type(plate) ~= "table" then return false end
    npcFrame = npcFrame or buildNpcFrame()
    npcFrame:ClearAllPoints()
    if not pcall(npcFrame.SetPoint, npcFrame, "BOTTOM", plate, "TOP", 0, 6) then npcFrame:Hide(); return false end
    npcFrame.plate = plate
    npcFrame:Show()
    plateUnit = unit
    return true
end

-- A unit with a nameplate appeared: it is the arrow's NPC when its id is the one of the step.
local function plateAdded(unit)
    if plateUnit or not wantedNpc or not unit then return end
    local ok, guid = pcall(_G.UnitGUID, unit)
    if ok and npcOfGuid(guid) == wantedNpc and showOnPlate(unit) then plateGuid = guid end
end

-- After a step change: drop an arrow of a stale NPC, look at the plates that are shown already.
local function refreshPlates()
    if plateUnit then
        local ok, guid = pcall(_G.UnitGUID, plateUnit)
        if not (ok and wantedNpc and npcOfGuid(guid) == wantedNpc and guid == plateGuid) or not enabled() then hideNpcArrow() end
    end
    if plateUnit or not wantedNpc or not enabled() then return end
    local api = _G.C_NamePlate
    if type(api) ~= "table" or type(api.GetNamePlates) ~= "function" then return end
    local ok, plates = pcall(api.GetNamePlates)
    if not ok or type(plates) ~= "table" then return end
    for _, plate in ipairs(plates) do
        plateAdded(plate.namePlateUnitToken)
        if plateUnit then return end
    end
end

-- ------------------------------------------------------------------ screen arrow
local function savePosition()
    local point, _, relative, x, y = frame:GetPoint(1)
    if type(point) == "string" and type(x) == "number" and type(y) == "number" then
        local saved = cfg()
        saved.point, saved.relative, saved.x, saved.y = point, relative or point, x, y
    end
end

local function placeFrame()
    local saved = cfg()
    frame:ClearAllPoints()
    if type(saved.point) == "string" and type(saved.x) == "number" and type(saved.y) == "number" then
        frame:SetPoint(saved.point, UIParent, saved.relative or saved.point, saved.x, saved.y)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, DEFAULT_Y)
    end
end

local function shiftDown() return type(_G.IsShiftKeyDown) == "function" and _G.IsShiftKeyDown() == true end

-- Everything on the frame is hidden when there is nothing to point at; the frame itself keeps ticking so the arrow
-- comes back by itself once a position is known again.
local function setContent(shown)
    frame.arrow:SetShown(shown); frame.step:SetShown(shown); frame.distance:SetShown(shown)
end

local function tint(ahead)
    if frame.ahead == ahead then return end
    frame.ahead = ahead
    if ahead then frame.arrow:SetVertexColor(1, 1, 1) else frame.arrow:SetVertexColor(ratio[1], ratio[2], ratio[3]) end
end

local function wrap(angle)
    angle = angle % (2 * math.pi)
    if angle > math.pi then angle = angle - 2 * math.pi end
    return angle
end

local function hide()
    distance, bearing = nil, nil
    if state ~= "hidden" then state = "hidden"; setContent(false) end
end

-- (older clients and the test mock may lack texture rotation: the arrow then just does not turn)
local function setRotation(angle)
    if frame.arrow.SetRotation then frame.arrow:SetRotation(angle) end
end

-- Texture and place for the shape that is wanted: the arrow, or the chevron of the "here" state.
local function setShape(shape)
    if frame.shape == shape then return end
    frame.shape, frame.ahead = shape, nil
    frame.arrow:SetTexture(shape == "here" and TEXTURE_HERE or TEXTURE)
    frame.arrow:ClearAllPoints(); frame.arrow:SetPoint("TOP", frame, "TOP", 0, 0)
    if shape == "here" then setRotation(0); frame.arrow:SetVertexColor(1, 1, 1) end
end

-- One tick: where the step is, which state, rotation and bob. The texts are only set on every fourth tick.
local function update(texts)
    local step = Q.Current()
    if not (enabled() and NS.View.Now(step)) then return hide() end
    distance, bearing = Arrow.Locate(step, step.lead ~= nil)
    if not distance then return hide() end
    if state == "hidden" then setContent(true); texts = true end
    local here = plateUnit ~= nil or distance < HERE_YARDS or (state == "here" and distance < LEAVE_YARDS)
    if here then
        setShape("here")
        state = "here"
        frame.arrow:ClearAllPoints()
        frame.arrow:SetPoint("TOP", frame, "TOP", 0, -bobOf(A.Now()))
        frame.arrow:Show()
    else
        setShape("arrow")
        local facing = A.Facing()
        if facing then
            local angle = wrap(bearing - facing)
            setRotation(angle)
            local ahead = math.abs(angle) < AHEAD
            tint(ahead)
            state = ahead and "ahead" or "off"
            frame.arrow:Show()
        else
            state = "off"
            frame.arrow:Hide()
        end
    end
    if texts or frame.dirty then
        frame.dirty = false
        frame.step:SetText(goalName(step) or string.format(tr("Schritt %d", "Step %d"), stepIndex))
        frame.distance:SetText(here and tr("Da", "Here") or string.format(L.yards, math.floor(distance + 0.5)))
    end
end

-- What the arrow leads to: the NPC to talk to, the creature or object of the objective, else the quest.
goalName = function(step)
    if not step then return nil end
    local Tx = NS.Texts
    if step.kind == "R" then return Tx.StepTitle(step) end
    if step.lead then return NS.View.Card(step, true).title end
    local target = (step.site and step.site.who) or (step.task and step.task.target)
    return (target and Tx.TargetName(target)) or (step.quest and Tx.QuestName(step.quest)) or nil
end

local function build()
    local f = CreateFrame("Frame", "ZenialQuestArrow", UIParent)
    frame = f
    f:SetSize(110, 92)
    f:SetFrameStrata("MEDIUM"); f:SetMovable(true); f:SetClampedToScreen(true)
    f:EnableMouse(false)                       -- only while Shift is held, so it never catches clicks in the world
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) if shiftDown() and not A.Combat() then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePosition() end)
    placeFrame()

    f.arrow = f:CreateTexture(nil, "ARTWORK")
    f.arrow:SetSize(ARROW_SIZE, ARROW_SIZE)
    f.arrow:SetPoint("TOP", f, "TOP", 0, 0)
    f.arrow:SetTexture(TEXTURE)
    f.shape = "arrow"
    f.step = K.Text(f, "", "body", "gold")
    f.step:SetPoint("TOP", f, "TOP", 0, -(ARROW_SIZE + 6)); f.step:SetWidth(110); f.step:SetHeight(16)
    f.distance = K.Text(f, "", "caption", "textSoft")
    f.distance:SetPoint("TOP", f.step, "BOTTOM", 0, -1); f.distance:SetWidth(110); f.distance:SetHeight(14)
    for _, fs in ipairs({f.step, f.distance}) do
        fs:SetJustifyH("CENTER")
        fs:SetShadowOffset(1, -1); fs:SetShadowColor(0, 0, 0, .8)
    end

    local gr, gg, gb = Th.PaletteColor("gold")
    local dr, dg, db = Th.PaletteColor("goldDim")
    ratio = {dr / gr, dg / gg, db / gb}
    setContent(false)

    local since, textSince = 0, 0
    f:SetScript("OnUpdate", function(self, elapsed)
        since = since + elapsed
        if since < TICK then return end
        textSince = textSince + since
        since = 0
        local texts = textSince >= TEXT_TICK
        if texts then textSince = 0 end
        update(texts)
        local grab = shiftDown() and state ~= "hidden"
        if grab ~= self.grab then self.grab = grab; self:EnableMouse(grab) end
    end)
    f:Show()
    return f
end

-- ------------------------------------------------------------------ changes
-- Position of the current step in the list (1 = the current one), for the "Schritt" line.
local function indexOf(step)
    for i, s in ipairs(Q.Steps()) do
        if s.key == step.key then return i end
    end
    return 1
end

function Arrow.Refresh()
    if not Q.db then return end
    frame = frame or build()
    local step = Q.Current()
    stepIndex = step and indexOf(step) or 1
    wantedNpc = enabled() and npcOfStep(step) or nil
    frame.dirty = true
    refreshPlates()
    update(true)
end

-- For the tests and for a settings switch: "hidden", "ahead", "off" or "here".
function Arrow.State() return state end
function Arrow.Frame() return frame end
function Arrow.NpcFrame() return npcFrame end

local events = CreateFrame("Frame")
events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
events:SetScript("OnEvent", function(_, event, unit)
    if not Q.db then return end
    if event == "NAME_PLATE_UNIT_ADDED" then
        if enabled() then plateAdded(unit) end
    elseif unit == plateUnit then
        hideNpcArrow()
    end
end)

Q.OnChange(function() Arrow.Refresh() end)
