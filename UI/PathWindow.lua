local _, NS = ...
-- The path window: one shared window with the tabs "Pfad" (the steps, what is left out) and "Einstellungen"
-- (UI/Settings.lua). The list is rebuilt from NS.Quest after every change while the window is open.
local Q, L, Tx = NS.Quest, NS.Labels, NS.Texts
local Th, K, Window = NS.Theme, NS.Kit, NS.Window
local UI = NS.UI or {}
NS.UI = UI

local ROW_H, SECTION_H, EVENT_H = 28, 26, 20
local ICON_OF_UNIT = {kill = "pvp", item = "craft", object = "search", use = "star", explore = "pin"}

local view, pathPage

local function iconOf(step)
    if step.kind == "A" then return "plus" end
    if step.kind == "T" then return "check" end
    return ICON_OF_UNIT[step.task and step.task.unit] or "star"
end

-- The flat list of the path tab: summary, steps with their events, then the quests that are not in the path.
local function items()
    local list = {}
    if not Q.route or (Q.status ~= "ready") then
        local key = ({nodata = "nodata", nostart = "nostart", toohigh = "toohigh", error = "error"})[Q.status] or "planning"
        list[1] = {kind = "text", text = L[key]}
        return list
    end
    local route = Q.route
    local head = {}
    if route.seconds then
        local minutes = math.floor(route.seconds / 60 + 0.5)
        head[#head + 1] = string.format(L.pathTime, math.floor(minutes / 60), minutes % 60)
    end
    if route.endLevel then head[#head + 1] = string.format(L.pathEnd, route.endLevel) end
    if #head > 0 then list[#list + 1] = {kind = "text", text = table.concat(head, "  ·  ")} end
    local steps = Q.Steps()
    if #steps == 0 then list[#list + 1] = {kind = "text", text = L.pathEmpty} end
    for n, step in ipairs(steps) do
        for _, ev in ipairs(step.before or {}) do
            local text = Tx.EventText(ev)
            if text then list[#list + 1] = {kind = "event", text = text} end
        end
        list[#list + 1] = {kind = "step", step = step, n = n}
    end
    local off = Q.OffPath()
    if #off > 0 then
        list[#list + 1] = {kind = "section", text = L.offPath}
        for _, entry in ipairs(off) do list[#list + 1] = {kind = "off", off = entry} end
    end
    return list
end

local function newRow(content)
    local row = CreateFrame("Button", nil, content)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    Th.StyleRow(row)
    row.num = K.Text(row, "", "caption", "muted")
    row.icon = K.Icon(row, "plus", 16, "gold")
    row.title = K.Text(row, "", "body", "text")
    row.detail = K.Text(row, "", "caption", "dim")
    for _, fs in ipairs({row.num, row.title, row.detail}) do fs:SetWordWrap(false); fs:SetJustifyH("LEFT"); fs:SetHeight(16) end
    row.button = Th.Button(row, "", 100, 20, function()
        if row.action then row.action() end
    end, "secondary")
    row.button:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    -- same as the step window: tooltip, click (quest log or waypoint, shift = chat link), right-click menu
    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if self.step then UI.StepMenu(self, self.step) end
        elseif self.step then
            UI.StepClick(self.step)
        elseif self.qid then
            UI.StepClick(nil, self.qid)
        end
    end)
    -- hooked: the row style keeps its own hover highlight
    row:HookScript("OnEnter", function(self)
        if self.step or self.qid then UI.StepTooltip(self, self.step, self.qid) end
    end)
    row:HookScript("OnLeave", function() UI.HideTooltip() end)
    return row
end

local function place(fs, row, x, width, point)
    fs:ClearAllPoints(); fs:SetPoint("LEFT", row, "LEFT", x, 0); fs:SetWidth(width)
end

local function fill(row, item, width)
    row.qid, row.step, row.action = nil, nil, nil
    row.num:SetText(""); row.icon:Hide(); row.detail:SetText(""); row.button:Hide()
    Th.Font(row.title, "body", "text")
    local kind, height, flat = item.kind, ROW_H, false
    if kind == "text" then
        flat, height = true, EVENT_H + 4
        place(row.title, row, 12, width - 24)
        row.title:SetText(item.text); Th.Font(row.title, "body", "textSoft")
    elseif kind == "event" then
        flat, height = true, EVENT_H
        place(row.title, row, 34, width - 46)
        row.title:SetText(item.text); Th.Font(row.title, "caption", "dim")
    elseif kind == "section" then
        flat, height = true, SECTION_H
        place(row.title, row, 12, width - 24)
        row.title:SetText(K.Upper(item.text)); Th.Font(row.title, "overline", "goldDim")
    elseif kind == "step" then
        local step = item.step
        row.qid, row.step = step.quest, step
        place(row.num, row, 8, 24); row.num:SetText(item.n)
        row.icon:ClearAllPoints(); row.icon:SetPoint("LEFT", row, "LEFT", 34, 0)
        Th.SetIcon(row.icon, iconOf(step), step.onTheWay and "dim" or "gold"); row.icon:Show()
        place(row.title, row, 56, 300)
        row.title:SetText(Tx.StepTitle(step))
        if step.onTheWay then Th.Font(row.title, "body", "dim") end
        local detail = Tx.StepDetail(step)
        if step.onTheWay then detail = detail and (detail .. "  ·  " .. L.onTheWay) or L.onTheWay end
        place(row.detail, row, 362, width - 362 - 112)
        row.detail:SetText(detail or "")
        row.button:SetText(L.skip); row.button:SetWidth(100); row.button:Show()
        row.action = function() Q.SkipStep(step.key) end
    else                                            -- a quest that is not in the path
        local off = item.off
        row.qid = off.quest
        place(row.title, row, 12, 330)
        row.title:SetText(Tx.QuestName(off.quest))
        place(row.detail, row, 350, width - 350 - 140)
        row.detail:SetText(Tx.ReasonText(off))
        if off.code == "skipped" then
            row.button:SetText(L.unskip); row.button:SetWidth(128); row.button:Show()
            row.action = function() Q.Unskip(off.quest) end
        end
    end
    Th.UpdateRow(row, {flat = flat})
    row:EnableMouse(not flat)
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

Q.OnChange(function()
    if view and view.frame:IsShown() and view:CurrentPage() == "path" then layout() end
end)
