-- Entry points of the Quest window for the shared launcher (Options -> AddOns, minimap icon).
local _, ns = ...
ns.LauncherSpec = {
    openSettings = function()
        if ns.UI and ns.Quest and ns.Quest.db then ns.UI.OpenSettings() end
    end,
    -- the icon shows and hides the step window; the path opens from the window itself
    openMain = function()
        if ns.UI and ns.Quest and ns.Quest.db then ns.UI.ToggleStepBar() end
    end,
    minimapStatus = function()
        local Q = ns.Quest
        if Q and Q.db and Q.db.ui and Q.db.ui.stepBarShown == false then return ns.Labels.stepBarHidden end
        return nil
    end,
}
