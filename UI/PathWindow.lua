local _, NS = ...
-- The path window: one shared window with the tabs "Pfad" (the steps by zone, what is left out) and "Einstellungen"
-- (UI/Settings.lua). The list is rebuilt from NS.Quest after every change while the window is open; the rows are
-- reused, nothing is created per refresh.
local Q, L, Tx = NS.Quest, NS.Labels, NS.Texts
local Th, K, Window = NS.Theme, NS.Kit, NS.Window
local UI = NS.UI or {}
NS.UI = UI

local HEAD_H, ZONE_H, STEP_H, EVENT_H, OFFHEAD_H, TEXT_H = 48, 26, 36, 18, 28, 24
local BUTTON_W = 96

local view, pathPage
local offOpen = false                      -- "Not in the path" is folded away until the player opens it

local function clock(seconds)
    seconds = math.max(0, math.floor(seconds + 0.5))
    if seconds >= 3600 then return string.format("%d:%02d h", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)) end
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- Verb as it is, the name after the first colon in blue (styling only, same as the step window).
local function titleText(step)
    local title = Tx.StepTitle(step)
    local head, rest = string.match(title, "^(.-: )(.+)$")
    if not head then return title end
    return head .. "|cff" .. Th.PaletteHex("accentBlue") .. rest .. "|r"
end

local function mouseOver(frame)
    return type(frame.IsMouseOver) == "function" and frame:IsMouseOver()
end

-- Head of the tab: zones of the section with the level band, then time, end level, steps and quests.
local function headItem(route, steps)
    local section, names, seen = route.section, {}, {}
    for _, z in ipairs(section and section.zones or {}) do
        local name = Tx.ZoneName(z)
        if name and not seen[name] then seen[name] = true; names[#names + 1] = name end
    end
    local band = ""
    if section and section.from and section.to then
        local from, to = math.floor(section.from), math.ceil(section.to)
        band = from == to and tostring(from) or (from .. "–" .. to)
    end
    local quests, counted = 0, {}
    for _, step in ipairs(steps) do
        if step.quest and not counted[step.quest] then counted[step.quest] = true; quests = quests + 1 end
    end
    local meta = {}
    if route.seconds then
        local minutes = math.floor(route.seconds / 60 + 0.5)
        meta[#meta + 1] = string.format(L.pathTime, math.floor(minutes / 60), minutes % 60)
    end
    if route.endLevel then meta[#meta + 1] = string.format(L.pathEnd, route.endLevel) end
    meta[#meta + 1] = string.format(L.steps, #steps)
    meta[#meta + 1] = string.format(L.pathQuests, quests)
    return {kind = "head", text = table.concat(names, ", "), band = band, meta = table.concat(meta, "  ·  ")}
end

-- The flat list of the path tab: head, steps grouped by zone with their events, then the quests not in the path.
local function items()
    local list = {}
    if not Q.route or (Q.status ~= "ready") then
        local key = ({nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"})[Q.status] or "planning"
        list[1] = {kind = "text", text = L[key]}
        return list
    end
    local steps = Q.Steps()
    if #steps == 0 then
        list[1] = {kind = "text", text = L.pathEmpty}
    else
        list[1] = headItem(Q.route, steps)
        local card = NS.Group.Card()                         -- one line, for elite, group and dungeon quests only
        if card then list[2] = {kind = "partners", card = card, step = steps[card.index]} end
    end
    -- a step without a place stays in the zone before it; the zone header counts the steps up to the next change
    local zone, zoneItem
    for n, step in ipairs(steps) do
        local z = step.site and step.site.zone
        if z and z ~= zone then
            zone = z
            zoneItem = {kind = "zone", text = Tx.ZoneName(z) or "?", count = 0}
            list[#list + 1] = zoneItem
        end
        if zoneItem then zoneItem.count = zoneItem.count + 1 end
        for _, ev in ipairs(step.before or {}) do
            local text = Tx.EventText(ev)
            if text then list[#list + 1] = {kind = "event", text = text} end
        end
        list[#list + 1] = {kind = "step", step = step, n = n}
    end
    local off = Q.OffPath()
    if #off > 0 then
        list[#list + 1] = {kind = "offhead", text = string.format(L.offPathCount, #off), open = offOpen}
        if offOpen then
            for _, entry in ipairs(off) do list[#list + 1] = {kind = "off", off = entry} end
        end
    end
    return list
end

local function put(fs, row, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", row, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", row, "TOPRIGHT", -right, -y) end
end

-- The leave-out button of a step shows only while the mouse is on the row; the time makes room for it.
local function showHover(row, over)
    if not row.hoverOnly then return end
    row.button:SetShown(over); row.time:SetShown(not over)
end

local function newRow(content)
    local row = CreateFrame("Button", nil, content)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    Th.StyleRow(row)
    row.num = K.Text(row, "", "body", "dim")
    row.title = K.Text(row, "", "body", "text")
    row.time = K.Text(row, "", "caption", "dim")
    row.detail = K.Text(row, "", "caption", "dim")
    row.chevron = K.Icon(row, "chevronRight", 14, "goldDim")
    for _, fs in ipairs({row.num, row.title, row.time, row.detail}) do fs:SetWordWrap(false); fs:SetJustifyH("LEFT"); fs:SetHeight(16) end
    row.time:SetJustifyH("RIGHT"); row.time:SetHeight(14); row.detail:SetHeight(14)
    row.button = Th.Button(row, "", BUTTON_W, 22, function()
        if row.action then row.action() end
    end, "secondary")
    row.button:SetPoint("TOPRIGHT", row, "TOPRIGHT", -8, -6)
    row.button:HookScript("OnLeave", function() if not mouseOver(row) then showHover(row, false) end end)
    -- same as the step window: tooltip, click (quest log or waypoint, shift = chat link), right-click menu
    row:SetScript("OnClick", function(self, button)
        if self.toggle then
            offOpen = not offOpen
            if pathPage and pathPage.refresh then pathPage.refresh() end
        elseif button == "RightButton" then
            if self.step then UI.StepMenu(self, self.step) end
        elseif self.step then
            UI.StepClick(self.step)
        elseif self.qid then
            UI.StepClick(nil, self.qid)
        end
    end)
    -- hooked: the row style keeps its own hover highlight
    row:HookScript("OnEnter", function(self)
        showHover(self, true)
        if self.step or self.qid then UI.StepTooltip(self, self.step, self.qid) end
    end)
    row:HookScript("OnLeave", function(self)
        if not mouseOver(self) then showHover(self, false) end
        UI.HideTooltip()
    end)
    return row
end

-- Fills a (reused) row for an item and returns its height.
local function fill(row, item, width)
    row.qid, row.step, row.action, row.toggle, row.hoverOnly = nil, nil, nil, nil, false
    row.num:SetText(""); row.detail:SetText(""); row.time:SetText(""); row.time:Show()
    row.button:Hide(); row.chevron:Hide()
    Th.Font(row.title, "body", "text"); Th.Font(row.detail, "caption", "dim")
    local kind, height, flat, section, selected = item.kind, STEP_H, false, false, false
    if kind == "text" then
        flat, height = true, TEXT_H
        put(row.title, row, 12, 4, 12)
        row.title:SetText(item.text); Th.Font(row.title, "body", "textSoft")
    elseif kind == "head" then
        flat, height = true, HEAD_H
        put(row.title, row, 12, 6, 70)
        row.title:SetText(item.text); Th.Font(row.title, "heading", "text")
        row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -4); row.time:SetWidth(60)
        row.time:SetText(item.band); Th.Font(row.time, "heading", "gold"); row.time:SetHeight(18)
        put(row.detail, row, 12, 26, 12)
        row.detail:SetText(item.meta); Th.Font(row.detail, "caption", "textSoft")
    elseif kind == "partners" then
        row.qid, row.step = item.card.quest, item.step
        put(row.title, row, 12, 4, 12)
        row.title:SetText(Tx.QuestName(item.card.quest))
        local names = {}
        for i = 1, math.min(3, #item.card.partners) do names[i] = NS.Group.Line(item.card.partners[i]) end
        put(row.detail, row, 12, 20, 12)
        row.detail:SetText(table.concat(names, "; ")); Th.Font(row.detail, "caption", "accentBlue")
    elseif kind == "zone" then
        flat, section, height = true, true, ZONE_H
        put(row.title, row, 12, 8, 80)
        row.title:SetText(item.text); Th.Font(row.title, "body", "goldDim")
        row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -9); row.time:SetWidth(70)
        row.time:SetText(string.format(L.steps, item.count)); Th.Font(row.time, "caption", "dim"); row.time:SetHeight(14)
    elseif kind == "event" then
        flat, height = true, EVENT_H
        put(row.title, row, 36, 1, 12)
        row.title:SetText(item.text); Th.Font(row.title, "caption", "dim"); row.title:SetHeight(14)
    elseif kind == "step" then
        local step = item.step
        row.qid, row.step = step.quest, step
        selected = item.n == 1
        put(row.num, row, 8, 4, nil); row.num:SetWidth(26); row.num:SetText(item.n); Th.Font(row.num, "body", "dim")
        put(row.title, row, 36, 4, 70)
        row.title:SetText(step.onTheWay and Tx.StepTitle(step) or titleText(step))
        if step.onTheWay then Th.Font(row.title, "body", "dim") end
        row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10, -6); row.time:SetWidth(56)
        row.time:SetText(step.at and clock(step.at) or ""); Th.Font(row.time, "caption", "dim"); row.time:SetHeight(14)
        local detail = Tx.StepDetail(step)
        if step.onTheWay then detail = detail and (detail .. "  ·  " .. L.onTheWay) or L.onTheWay end
        put(row.detail, row, 36, 20, 10)
        row.detail:SetText(detail or ""); Th.Font(row.detail, "caption", "textSoft")
        row.button:SetText(L.skip); row.button:SetWidth(BUTTON_W)
        row.action = function() Q.SkipStep(step.key) end
        row.hoverOnly = true
    elseif kind == "offhead" then
        height = OFFHEAD_H
        row.toggle = true
        row.chevron:ClearAllPoints(); row.chevron:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -7)
        Th.SetIcon(row.chevron, item.open and "chevronDown" or "chevronRight", "goldDim"); row.chevron:Show()
        put(row.title, row, 32, 6, 12)
        row.title:SetText(item.text); Th.Font(row.title, "body", "goldDim")
    else                                            -- a quest that is not in the path
        local off = item.off
        row.qid = off.quest
        put(row.title, row, 12, 4, BUTTON_W + 20)
        row.title:SetText(off.quest and Tx.QuestName(off.quest) or string.format(L.grind, off.arg))
        put(row.detail, row, 12, 20, 12)
        row.detail:SetText(Tx.ReasonText(off))
        if off.code == "skipped" or off.code == "skipStep" or off.code == "skipGrind" then
            row.button:SetText(L.bringBack); row.button:SetWidth(BUTTON_W); row.button:Show()
            row.action = function() Q.Unskip(off.key or off.quest) end
        end
    end
    Th.UpdateRow(row, {flat = flat, section = section, selected = selected})
    row:EnableMouse(not flat or row.toggle == true)
    row:SetHeight(height)
    row:SetWidth(width)
    return height
end

local function layout()
    local page = pathPage
    if not page then return end
    page.rows = page.rows or {}
    local width = view.formWidth
    local y = 0
    local list = items()
    for i, item in ipairs(list) do
        local row = page.rows[i]
        if not row then row = newRow(page.content); page.rows[i] = row end
        local height = fill(row, item, width)
        row:ClearAllPoints(); row:SetPoint("TOPLEFT", page.content, "TOPLEFT", 0, -y)
        row:Show()
        y = y + height
    end
    for i = #list + 1, #page.rows do page.rows[i]:Hide() end
    page.content:SetHeight(math.max(1, y + 8))
end

local function buildPath(page)
    pathPage = page
    page.refresh = layout
end

local function savePosition(point, relative, x, y)
    Q.db.ui.pathWindow = {point = point, relative = relative, x = x, y = y}
end
local function loadPosition()
    local saved = Q.db and Q.db.ui.pathWindow
    if type(saved) == "table" then return saved.point, saved.relative, saved.x, saved.y end
end

local function version()
    local api = _G.C_AddOns
    if type(api) == "table" and type(api.GetAddOnMetadata) == "function" then return api.GetAddOnMetadata("ZenialQuest", "Version") end
end

local function ensure()
    if view then return view end
    view = Window.New({
        name = "ZenialQuestPath", label = "Quest", version = version, height = 560,
        position = {load = loadPosition, save = savePosition},
        pages = {
            {key = "path", title = L.path, subtitle = L.title, icon = "quests", build = buildPath},
            {key = "settings", title = L.settings, subtitle = L.title, icon = "settings", build = function(page, v) UI.BuildSettings(page, v) end},
        },
    })
    return view
end

function UI.OpenPath(page) ensure():Open(page or "path") end
function UI.OpenSettings() UI.OpenPath("settings") end
function UI.TogglePath()
    local v = ensure()
    if v.frame:IsShown() then v:Close() else v:Open("path") end
end

function UI.RefreshPath()
    if view and view.frame:IsShown() and view:CurrentPage() == "path" then layout() end
end
Q.OnChange(function()
    if view and view.frame:IsShown() and view:CurrentPage() == "path" then layout() end
end)
