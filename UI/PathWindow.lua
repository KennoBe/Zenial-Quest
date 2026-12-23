local _, NS = ...
-- The path window: one shared window with the tabs "Pfad" and "Einstellungen" (UI/Settings.lua). "Pfad" is the planning
-- view: the region with what is done (counted) and what is expected (estimated), the steps in sections by zone or
-- dungeon that fold, what the player left out with the way back, and the quests that are not in the path with the
-- reason. Symbols and names of the steps are those of the step window (UI/StepView.lua). The list is rebuilt from
-- NS.Quest after every change while the window is open; the rows are reused, nothing is created per refresh.
local Q, L, Tx, V = NS.Quest, NS.Labels, NS.Texts, NS.View
local Th, K, Window = NS.Theme, NS.Kit, NS.Window
local UI = NS.UI or {}
NS.UI = UI

local HEAD_H, SECTION_H, STEP_H, EVENT_H, PARTNER_H, OFF_H, TEXT_H = 78, 30, 24, 20, 38, 38, 24
local NUM_X, ICON_X, TITLE_X, TIME_W = 6, 44, 60, 62   -- columns of a step: number, symbol, name, then detail and time
local DETAIL_AT = 0.56                     -- the detail column starts at this part of the width
local BUTTON_W = 110
local OPEN_STEPS = 12                      -- sections are open until this many steps are shown, the later ones folded

local view, pathPage
local open = {}                            -- what the player folded or unfolded, by section

-- Left out by the player himself: he can take it back.
local MINE = {skipped = true, skipStep = true, skipGrind = true}

local function mouseOver(frame)
    return type(frame.IsMouseOver) == "function" and frame:IsMouseOver()
end

local function span(seconds)
    local minutes = math.floor((seconds or 0) / 60 + 0.5)
    if minutes < 1 then return "" end
    return minutes < 60 and string.format("+%d min", minutes) or string.format("+%d:%02d h", math.floor(minutes / 60), minutes % 60)
end

-- Quests of the section turned in, and all of them that belong to the path (those and the ones still in it).
local function progress(route, steps)
    local completed, seen, done, left = route.state and route.state.completed or {}, {}, 0, 0
    for _, step in ipairs(steps) do
        if step.quest and not seen[step.quest] then seen[step.quest] = true; left = left + 1 end
    end
    for _, key in ipairs(route.section and route.section.steps or {}) do
        local qid = NS.Route.ParseKey(key)
        if qid and not seen[qid] then
            seen[qid] = true
            if completed[qid] then done = done + 1 end
        end
    end
    return done, done + left
end

local function headItem(route, steps)
    local section, names, seen = route.section, {}, {}
    for _, z in ipairs(section and section.zones or {}) do
        local name = Tx.ZoneName(z)
        if name and not seen[name] then seen[name] = true; names[#names + 1] = name end
    end
    local band = ""
    if section and section.from and section.to and section.to > 0 then
        band = string.format(L.levelRange, math.max(1, math.floor(section.from)), math.floor(section.to))
    end
    local done, total = progress(route, steps)
    local last, forecast = steps[#steps], nil
    local seconds, level = route.seconds or (last and last.at), route.endLevel or (last and last.level)
    if seconds and level then forecast = string.format(L.pathForecast, V.About(seconds), math.floor(level))
    elseif seconds then forecast = string.format(L.pathForecastTime, V.About(seconds)) end
    return {kind = "head", text = table.concat(names, ", "), band = band, done = done, total = total, forecast = forecast}
end

-- The flat list of the path tab: head, sections with their steps and events, left out by the player, not in the path.
local function items()
    local list = {}
    if not Q.route or (Q.status ~= "ready") then
        local key = ({nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"})[Q.status] or "planning"
        list[1] = {kind = "text", text = L[key]}
        return list
    end
    local steps = Q.Steps()
    if #steps == 0 then
        list[1] = {kind = "text", text = Tx.FullLog(Q.route) or L.pathEmpty}
    else
        list[1] = headItem(Q.route, steps)
        local card = NS.Group.Card()                         -- one line, for elite, group and dungeon quests only
        if card then list[2] = {kind = "partners", card = card, step = steps[card.index]} end
    end
    -- sections: steps in a row in the same zone or dungeon; a step without a place stays in the one before it
    local sections, current, times = {}, nil, {}
    for n, step in ipairs(steps) do
        local site = step.site
        local dungeon = site and site.dungeon and site.dungeon ~= 0 and site.dungeon or nil
        local place = dungeon or (site and site.zone)
        if not current or (place and place ~= current.place) then
            local id = tostring(place)
            times[id] = (times[id] or 0) + 1
            current = {place = place, dungeon = dungeon, key = id .. "#" .. times[id], first = n, last = n}
            sections[#sections + 1] = current
        end
        current.last = n
    end
    local shown = 0
    for _, s in ipairs(sections) do
        local from, last = s.first > 1 and steps[s.first - 1].at or 0, steps[s.last]
        local isOpen = open[s.key]
        if isOpen == nil then isOpen = shown < OPEN_STEPS end
        local count = s.last - s.first + 1
        local meta = string.format(count == 1 and L.stepsOne or L.steps, count)
        if last.at and from and last.at - from >= 30 then meta = string.format(L.sectionMeta, meta, V.About(last.at - from)) end
        if last.level then meta = string.format(L.sectionMeta, meta, string.format(L.sectionLevel, math.floor(last.level))) end
        list[#list + 1] = {kind = "section", key = s.key, open = isOpen, glyph = s.dungeon and "dungeon" or nil,
            text = s.place and Tx.ZoneName(s.place) or L.noPlace, meta = meta}
        if isOpen then
            shown = shown + count
            if s.first == 1 and steps[1].lead then list[#list + 1] = {kind = "way", step = steps[1]} end
            for n = s.first, s.last do
                local step = steps[n]
                for _, ev in ipairs(step.before or {}) do
                    local text = Tx.EventText(ev)
                    local transport = n == 1 and step.lead and (ev.e == "travel" or ev.e == "hearth")      -- a row of its own
                    if text and not transport then list[#list + 1] = {kind = "event", text = text, glyph = V.EventGlyph(ev), warn = ev.gap} end
                end
                list[#list + 1] = {kind = "step", step = step, n = n}
            end
        end
    end
    local mine, others = {}, {}
    for _, off in ipairs(Q.OffPath()) do
        local target = MINE[off.code] and mine or others
        target[#target + 1] = off
    end
    local function group(key, label, entries, openFirst, action)
        if #entries == 0 then return end
        local isOpen = open[key]
        if isOpen == nil then isOpen = openFirst end
        list[#list + 1] = {kind = "section", key = key, open = isOpen, text = string.format(label, #entries), off = true, action = action}
        if isOpen then for _, off in ipairs(entries) do list[#list + 1] = {kind = "off", off = off} end end
    end
    group("mine", L.leftOutCount, mine, true, #mine > 1 and function() Q.ResetSkips() end or nil)
    group("others", L.offPathCount, others, false)
    return list
end

local function put(fs, row, x, y, right)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", row, "TOPLEFT", x, -y)
    if right then fs:SetPoint("TOPRIGHT", row, "TOPRIGHT", -right, -y) end
end

-- The leave-out button of a step shows only while the mouse is on the row; the detail and the time make room for it.
local function showHover(row, over)
    if not row.hoverOnly then return end
    row.button:SetShown(over); row.time:SetShown(not over); row.detail:SetShown(not over)
end

local function newRow(content)
    local row = CreateFrame("Button", nil, content)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    Th.StyleRow(row)
    row.num = K.Text(row, "", "caption", "dim")
    row.title = K.Text(row, "", "body", "text")
    row.time = K.Text(row, "", "caption", "dim")
    row.detail = K.Text(row, "", "caption", "dim")
    row.icon = K.Icon(row, "chevronRight", 14, "dim")
    row.sep = row:CreateTexture(nil, "ARTWORK"); row.sep:SetHeight(1)
    row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0); row.sep:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
    Th.Tint(row.sep, "SetColorTexture", "line")
    row.bar = K.ProgressBar(row, {width = 100, height = 6})
    Th.Tint(row.bar.track, "SetColorTexture", "line")
    for _, fs in ipairs({row.num, row.title, row.time, row.detail}) do fs:SetWordWrap(false); fs:SetJustifyH("LEFT"); fs:SetHeight(14) end
    row.title:SetHeight(16); row.num:SetJustifyH("RIGHT"); row.time:SetJustifyH("RIGHT")
    row.button = Th.Button(row, "", BUTTON_W, 20, function()
        if row.action then row.action(row.button) end
    end, "secondary")
    row.button:HookScript("OnLeave", function() if not mouseOver(row) then showHover(row, false) end end)
    -- same as the step window: tooltip, click (quest log or waypoint, shift = chat link), right-click menu
    row:SetScript("OnClick", function(self, button)
        if self.toggle then
            open[self.toggle] = not self.isOpen
            if pathPage and pathPage.refresh then pathPage.refresh() end
        elseif button == "RightButton" then
            if self.entry then UI.StepMenu(self, self.entry) end
        elseif self.entry then
            UI.StepClick(self.entry)
        elseif self.qid then
            UI.StepClick(nil, self.qid)
        end
    end)
    -- hooked: the row style keeps its own hover highlight
    row:HookScript("OnEnter", function(self)
        showHover(self, true)
        if self.entry or self.qid then UI.StepTooltip(self, self.entry, self.qid) end
    end)
    row:HookScript("OnLeave", function(self)
        if not mouseOver(self) then showHover(self, false) end
        UI.HideTooltip()
    end)
    return row
end

local function style(fs, role, key, value)
    Th.Font(fs, role, key); fs:SetText(value or ""); fs:Show()
end

local function icon(row, glyph, key, x, height, size)
    V.SetGlyph(row.icon, glyph, key)
    row.icon:SetSize(size or 14, size or 14)
    row.icon:ClearAllPoints(); row.icon:SetPoint("CENTER", row, "TOPLEFT", x, -height / 2)
    row.icon:Show()
end

local function button(row, label, y, action, shown)
    row.button:ClearAllPoints(); row.button:SetPoint("TOPRIGHT", row, "TOPRIGHT", -8, -y)
    row.button:SetText(label); row.button:SetWidth(BUTTON_W)
    row.action = action
    row.button:SetShown(shown)
end

local FILL = {}

function FILL.text(row, item)
    put(row.title, row, 12, 4, 12)
    style(row.title, "body", "textSoft", item.text)
    return TEXT_H, {flat = true}
end

-- The region: name and level range, then what is done (a bar, counted), then what is expected (words, "estimate").
function FILL.head(row, item, width)
    local choice = #Q.SectionChoices() > 0 or #Q.DungeonChoices() > 0
    put(row.title, row, 12, 8, choice and BUTTON_W + 20 or 12)
    style(row.title, "heading", "text", item.text .. (item.band ~= "" and "  |cff" .. Th.PaletteHex("dim") .. item.band .. "|r" or ""))
    button(row, L.chooseZone, 6, function(self) UI.ZoneMenu(self) end, choice)
    local done = string.format(L.pathDone, item.done, item.total)
    row.bar:ClearAllPoints(); row.bar:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -40)
    row.bar:SetBarWidth(math.max(40, width - 24 - 190)); row.bar:SetValue(item.done, item.total); row.bar:Show()
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -36); row.time:SetWidth(180)
    style(row.time, "caption", "textSoft", done)
    put(row.detail, row, 12, 54, 12)
    style(row.detail, "caption", "dim", item.forecast)
    return HEAD_H, {flat = true}
end

function FILL.partners(row, item)
    row.qid, row.step, row.entry = item.card.quest, item.step, {step = item.step}
    icon(row, "group", "warning", 20, PARTNER_H)
    put(row.title, row, 38, 4, 12)
    style(row.title, "body", "text", Tx.QuestName(item.card.quest))
    local names = {}
    for i = 1, math.min(3, #item.card.partners) do names[i] = NS.Group.Line(item.card.partners[i]) end
    put(row.detail, row, 38, 20, 12)
    style(row.detail, "caption", "accentBlue", table.concat(names, "; "))
    return PARTNER_H, {}
end

function FILL.section(row, item)
    row.toggle, row.isOpen = item.key, item.open
    row.sep:Show()
    icon(row, item.open and "chevronDown" or "chevronRight", "dim", 14, SECTION_H, 12)
    local right = item.action and BUTTON_W + 16 or 12
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -right, -8); row.time:SetWidth(230)
    style(row.time, "caption", "dim", item.meta)
    put(row.title, row, 26, 7, item.off and right or 248)
    style(row.title, "body", item.off and "textSoft" or "text", item.text .. (item.glyph and "  |cff" .. Th.PaletteHex("warning") .. L.dungeon .. "|r" or ""))
    if item.action then button(row, L.bringAllBack, 5, item.action, true) end
    return SECTION_H, {}
end

function FILL.event(row, item)
    icon(row, item.glyph, item.warn and "warning" or "dim", ICON_X, EVENT_H, 12)
    put(row.title, row, TITLE_X, 2, 12)
    style(row.title, "caption", item.warn and "warning" or "dim", item.text)
    return EVENT_H, {still = true}
end

-- The transport to the first step: what is to do now, left out on its own.
function FILL.way(row, item, width)
    local step = item.step
    local view = V.Card(step, true)
    row.entry = {step = step, way = true}
    icon(row, view.type, "gold", ICON_X, STEP_H)
    local split = math.floor(width * DETAIL_AT)
    put(row.title, row, TITLE_X, 4, width - split + 8)
    style(row.title, "body", "goldText", UI.EntryTitle(row.entry))
    put(row.detail, row, split, 5, TIME_W + 12)
    style(row.detail, "caption", "dim", view.place)
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10, -5); row.time:SetWidth(TIME_W)
    style(row.time, "caption", "gold", L.now)
    button(row, L.skip, 2, function() Q.SkipWay(step) end, false)
    row.hoverOnly = true
    return STEP_H, {selected = true}
end

function FILL.step(row, item, width)
    local step, now = item.step, item.n == 1 and not item.step.lead
    row.qid, row.step, row.entry = step.quest, step, {step = step}
    put(row.num, row, NUM_X, 5); row.num:SetWidth(24)
    style(row.num, "caption", "dim", item.n)
    icon(row, V.Type(step), now and "gold" or "textSoft", ICON_X, STEP_H)
    local split = math.floor(width * DETAIL_AT)
    local count, verb = V.Count(step), V.StepVerb(step)
    put(row.title, row, TITLE_X, 4, width - split + 8)
    style(row.title, "body", now and "goldText" or (step.onTheWay and "dim" or "text"),
        (verb and "|cff" .. Th.PaletteHex("dim") .. verb .. "|r " or "") .. V.Title(step) .. (count and "  |cff" .. Th.PaletteHex("dim") .. count .. "|r" or ""))
    local heavy = V.Heavy(step.quest)
    local parts = {}
    if heavy then parts[1] = heavy == "dungeon" and L.dungeonQuest or L.groupQuest end
    parts[#parts + 1] = V.Detail(step)
    if step.onTheWay then parts[#parts + 1] = L.onTheWay end
    put(row.detail, row, split, 5, TIME_W + 12)
    style(row.detail, "caption", heavy and "warning" or "dim", table.concat(parts, ", "))
    row.time:ClearAllPoints(); row.time:SetPoint("TOPRIGHT", row, "TOPRIGHT", -10, -5); row.time:SetWidth(TIME_W)
    style(row.time, "caption", now and "gold" or "dim", now and L.now or span(step.at))
    button(row, L.skip, 2, function() UI.SkipEntry({step = step}) end, false)
    row.hoverOnly = true
    return STEP_H, {selected = now}
end

-- A quest that is not in the path: its name and why; what the player left out comes back with the button.
function FILL.off(row, item)
    local off = item.off
    row.qid = off.quest
    local mine = MINE[off.code]
    put(row.title, row, 26, 4, mine and BUTTON_W + 20 or 12)
    style(row.title, "body", "text", off.quest and Tx.QuestName(off.quest) or string.format(L.grind, off.arg))
    local plain = off.code == "skipped"                       -- the head of the section says it already
    if not plain then
        put(row.detail, row, 26, 20, mine and BUTTON_W + 20 or 12)
        style(row.detail, "caption", "dim", Tx.ReasonText(off))
    end
    if mine then button(row, L.bringBack, plain and 2 or 9, function() Q.Unskip(off.key or off.quest) end, true) end
    return plain and STEP_H or OFF_H, {}
end

-- Fills a (reused) row for an item and returns its height.
local function fill(row, item, width)
    row.qid, row.step, row.entry, row.action, row.toggle, row.hoverOnly = nil, nil, nil, nil, nil, false
    for _, part in ipairs({row.num, row.title, row.time, row.detail, row.icon, row.sep, row.bar, row.button}) do part:Hide() end
    local height, look = FILL[item.kind](row, item, width)
    Th.UpdateRow(row, {flat = look.flat, section = look.section, selected = look.selected})
    row:EnableMouse(not (look.flat or look.still))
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
