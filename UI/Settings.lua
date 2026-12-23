local _, NS = ...
-- The only settings place of ZENIAL Quest: the content of the "Einstellungen" tab of the path window, built with the
-- shared Form. Nothing of this is repeated in the step bar or the path tab.
local Q, L, Form = NS.Quest, NS.Labels, NS.Form
local UI = NS.UI or {}
NS.UI = UI

local DEFAULT = {density = "standard", goal = "schnell", dungeons = false, elite = false, classQuests = true, stepBarShown = true, mapLineShown = true, miniMapShown = true, tooltipLines = true, targetsShown = true,
    markTargets = true, arrowShown = true, autoAccept = false, autoTurnIn = false,
    measureGrind = false, groupHints = false, hideInstances = true}

local UI_KEYS = {stepBarShown = true, mapLineShown = true, miniMapShown = true, tooltipLines = true, targetsShown = true, markTargets = true, arrowShown = true,
    autoAccept = true, autoTurnIn = true, measureGrind = true,
    groupHints = true, hideInstances = true}

local function context()
    return {
        tr = function(value) return value end,
        default = function(key) return DEFAULT[key] end,
        read = function(key)
            if key == "density" then return UI.Density() end
            if UI_KEYS[key] then
                if DEFAULT[key] == false then return Q.db.ui[key] == true end      -- off unless switched on
                return Q.db.ui[key] ~= false
            end
            return Q.Option(key)
        end,
        write = function(key, value)
            if key == "density" then
                UI.SetDensity(value)
            elseif key == "stepBarShown" then
                if UI.SetStepBarShown then UI.SetStepBarShown(value) else Q.db.ui.stepBarShown = value end
            elseif key == "groupHints" then
                NS.Group.SetShown(value)
            elseif key == "hideInstances" then
                Q.db.ui.hideInstances = value
                if UI.RefreshStepBar then UI.RefreshStepBar() end
            elseif key == "mapLineShown" then
                Q.db.ui.mapLineShown = value
                if NS.MapLine then NS.MapLine.Refresh() end
            elseif key == "miniMapShown" then
                Q.db.ui.miniMapShown = value
                if NS.MiniMap then NS.MiniMap.Refresh() end
            elseif key == "arrowShown" then
                Q.db.ui.arrowShown = value
                if UI.Arrow and UI.Arrow.Refresh then UI.Arrow.Refresh() end
            elseif key == "autoAccept" or key == "autoTurnIn" or key == "measureGrind" or key == "tooltipLines" then
                Q.db.ui[key] = value
            elseif key == "targetsShown" or key == "markTargets" then
                Q.db.ui[key] = value
                if UI.ActionStrip and UI.ActionStrip.Refresh then UI.ActionStrip.Refresh() end
            else
                Q.SetOption(key, value)         -- plans anew; the path window follows through Q.OnChange
            end
        end,
    }
end

function UI.BuildSettings(page, view)
    local form = Form.New(context(), page.content, view.formWidth)
    page.form = form
    page.refresh = function()
        form:Refresh()
        page.content:SetHeight(math.max(1, form:Height()))
    end
    -- what the path contains
    form:Card(L.cardPath)
    form:Segment({key = "goal", label = L.goal, options = {{"schnell", L.goalFast}, {"komplett", L.goalAll}}})
    form:Toggle({key = "dungeons", label = L.dungeons})
    form:Toggle({key = "elite", label = L.elite})
    form:Toggle({key = "classQuests", label = L.classQuests})
    form:Buttons({{text = L.resetSkips, onClick = function() Q.ResetSkips() end}})
    -- what is shown
    form:Card(L.cardDisplay)
    form:Segment({key = "density", label = L.densityLong, options = {{"compact", L.compact}, {"standard", L.standard}, {"detailed", L.detailed}}})
    form:Toggle({key = "stepBarShown", label = L.showStepBar})
    form:Toggle({key = "hideInstances", label = L.hideInstances})
    form:Toggle({key = "mapLineShown", label = L.showMapLine})
    form:Toggle({key = "miniMapShown", label = L.showMiniMap})
    form:Toggle({key = "arrowShown", label = L.showArrow})
    form:Toggle({key = "tooltipLines", label = L.showTooltips})
    form:Toggle({key = "targetsShown", label = L.showTargets})
    -- what acts for the player
    form:Card(L.cardHelpers)
    form:Toggle({key = "markTargets", label = L.markTargets})
    form:Toggle({key = "autoAccept", label = L.autoAccept})
    form:Toggle({key = "autoTurnIn", label = L.autoTurnIn})
    form:Card(L.cardGroup)
    form:Toggle({key = "groupHints", label = L.groupHints})
    form:Card(L.preview)
    form:Toggle({key = "measureGrind", label = L.measureGrind})
    form:Note({text = function()
        local lines = {}
        for _, row in ipairs(NS.Measure and NS.Measure.Summary(5) or {}) do
            lines[#lines + 1] = string.format(L.measuredRate, row.level, BreakUpLargeNumbers and
                BreakUpLargeNumbers(math.floor(row.rate + 0.5)) or tostring(math.floor(row.rate + 0.5)), row.kills)
        end
        if #lines == 0 then return L.measuredNone end
        return table.concat(lines, "\n")
    end})
end
