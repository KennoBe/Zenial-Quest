local _, NS = ...
-- The only settings place of ZENIAL Quest: the content of the "Einstellungen" tab of the path window, built with the
-- shared Form. Nothing of this is repeated in the step bar or the path tab.
local Q, L, Form = NS.Quest, NS.Labels, NS.Form
local UI = NS.UI or {}
NS.UI = UI

local DEFAULT = {goal = "schnell", dungeons = false, elite = false, classQuests = true, stepBarShown = true, mapLineShown = true}

local function context()
    return {
        tr = function(value) return value end,
        default = function(key) return DEFAULT[key] end,
        read = function(key)
            if key == "stepBarShown" or key == "mapLineShown" then return Q.db.ui[key] ~= false end
            return Q.Option(key)
        end,
        write = function(key, value)
            if key == "stepBarShown" then
                Q.db.ui.stepBarShown = value
                if UI.RefreshStepBar then UI.RefreshStepBar() end
            elseif key == "mapLineShown" then
                Q.db.ui.mapLineShown = value
                if NS.MapLine then NS.MapLine.Refresh() end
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
    form:Card()
    form:Segment({key = "goal", label = L.goal, options = {{"schnell", L.goalFast}, {"komplett", L.goalAll}}})
    form:Toggle({key = "dungeons", label = L.dungeons})
    form:Toggle({key = "elite", label = L.elite})
    form:Toggle({key = "classQuests", label = L.classQuests})
    form:Card()
    form:Toggle({key = "stepBarShown", label = L.showStepBar})
    form:Toggle({key = "mapLineShown", label = L.showMapLine})
    form:Buttons({{text = L.resetSkips, onClick = function() Q.ResetSkips() end}})
end
