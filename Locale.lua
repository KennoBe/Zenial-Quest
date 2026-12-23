local _, NS = ...
-- German and English text. The client language only picks the text; no logic depends on it. Names come from the
-- client where it knows them (quest titles, NPCs it has seen), else from the data set in the client's language.
local function isGerman() return type(GetLocale) == "function" and GetLocale() == "deDE" end
function NS.Text(de, en) return isGerman() and de or en end
local tr = NS.Text

NS.Labels = {
    title = "ZENIAL Quest",
    accept = tr("Annehmen", "Accept"),
    turnin = tr("Abgeben", "Turn in"),
    kill = tr("Töten", "Kill"),
    collect = tr("Sammeln", "Collect"),
    use = tr("Benutzen", "Use"),
    talk = tr("Ansprechen", "Talk to"),
    explore = tr("Aufsuchen", "Go to"),
    startItem = tr("Gegenstand finden", "Find item"),
    at = tr("bei %s", "at %s"),
    grind = tr("Gegner töten bis Stufe %d", "Kill enemies until level %d"),
    grindAt = tr("%s, etwa %d", "%s, about %d"),
    gap = tr("Stufe %d fehlt: hier passt kein Gegner", "Level %d missing: no enemy fits here"),
    fly = tr("Fliegen: %s nach %s", "Fly: %s to %s"),
    hearth = tr("Ruhestein: %s", "Hearthstone: %s"),
    flightpoint = tr("Flugpunkt: %s", "Flight point: %s"),
    bind = tr("Ruhestein setzen: %s", "Set hearthstone: %s"),
    onTheWay = tr("nebenbei", "on the way"),
    yards = tr("%d m", "%d yd"),
    level = tr("Stufe %d", "Level %d"),
    steps = tr("%d Schritte", "%d steps"),
    -- states
    planning = tr("Pfad wird berechnet …", "Working out the path …"),
    nodata = tr("Keine Questdaten für diese Fraktion.", "No quest data for this faction."),
    nostart = tr("Für dieses Volk gibt es noch keinen Pfad.", "No path for this race yet."),
    toohigh = tr("Für deine Stufe gibt es noch keinen Pfad.", "No path for your level yet."),
    zeppelin = tr("Zeppelin nach %s", "Zeppelin to %s"),
    ship = tr("Schiff nach %s", "Ship to %s"),
    departure = tr("Abfahrt: %s", "Departure: %s"),
    showTargets = tr("Ziele und Questgegenstände im Schrittfenster", "Targets and quest items in the step window"),
    markTargets = tr("Gesuchte Gegner markieren", "Mark wanted enemies"),
    showArrow = tr("Pfeil zum Ziel", "Arrow to the goal"),
    autoAccept = tr("Quests des Pfads automatisch annehmen", "Accept path quests automatically"),
    autoTurnIn = tr("Quests des Pfads automatisch abgeben", "Turn in path quests automatically"),
    preview = tr("Vorschau", "Preview"),
    cardPath = tr("Pfad", "Path"),
    hideStepBar = tr("Fenster ausblenden", "Hide window"),
    hideStepBarHint = tr("Ausgeblendet. Ein Klick auf das ZENIAL-Symbol an der Minikarte zeigt das Fenster wieder.",
        "Hidden. A click on the ZENIAL icon at the minimap shows the window again."),
    stepBarHidden = tr("Schrittfenster ausgeblendet", "Step window hidden"),
    cardDisplay = tr("Anzeige", "Display"),
    cardHelpers = tr("Hilfen", "Helpers"),
    measureGrind = tr("EP beim Gegnertöten messen", "Measure XP from killing"),
    measuredRate = tr("Stufe %d: %s EP pro Stunde aus %d Gegnern", "Level %d: %s XP per hour from %d enemies"),
    measuredNone = tr("Noch keine Messwerte. Gezählt wird allein, ohne Erholungsbonus.", "No measurements yet. Counted solo, without rested bonus."),
    error = tr("Der Pfad konnte nicht berechnet werden.", "The path could not be worked out."),
    done = tr("Alles im Gebiet erledigt.", "Everything in the region is done."),
    -- settings
    goal = tr("Ziel", "Goal"),
    goalFast = tr("Schnell leveln", "Level fast"),
    goalAll = tr("Alle Quests", "All quests"),
    dungeons = tr("Dungeon-Quests", "Dungeon quests"),
    elite = tr("Gruppenquests", "Group quests"),
    classQuests = tr("Klassenquests", "Class quests"),
    skip = tr("Auslassen", "Leave out"),
    resetSkips = tr("Ausgelassenes zurücksetzen", "Reset left-out quests"),
    waypoint = tr("Wegpunkt", "Waypoint"),
    path = tr("Pfad", "Path"),
    offPath = tr("Nicht im Pfad", "Not in the path"),
    -- UI/StepBar.lua, UI/PathWindow.lua, UI/Settings.lua
    settings = tr("Einstellungen", "Settings"),
    showStepBar = tr("Schrittfenster anzeigen", "Show step window"),
    showMapLine = tr("Pfad auf der Weltkarte", "Path on the world map"),
    foldSteps = tr("Nächste Schritte einklappen", "Fold away the next steps"),
    unfoldSteps = tr("Nächste Schritte zeigen", "Show the next steps"),
    pathDone = tr("%d von %d Quests abgegeben", "%d of %d quests turned in"),
    pathForecast = tr("Noch %s, danach voraussichtlich Stufe %d", "Time left: %s, then probably level %d"),
    pathForecastTime = tr("Noch %s", "Time left: %s"),
    sectionMeta = tr("%s, %s", "%s, %s"),
    sectionLevel = tr("bis Stufe %d", "to level %d"),
    now = tr("jetzt", "now"),
    dungeon = tr("Dungeon", "Dungeon"),
    stepsOne = tr("%d Schritt", "%d step"),
    leftOutCount = tr("Von dir ausgelassen (%d)", "Left out by you (%d)"),
    bringAllBack = tr("Alle zurückholen", "Take all back"),
    pathEmpty = tr("Der Pfad ist leer.", "The path is empty."),
    -- UI round 2 (StepBar, MapLine, PathWindow)
    setWaypoint = tr("Wegpunkt setzen", "Set waypoint"),
    chooseZone = tr("Gebiet wählen", "Choose region"),
    zoneAuto = tr("Automatisch", "Automatic"),
    zoneChoice = tr("%s (%d–%d)", "%s (%d–%d)"),
    zoneOnly = tr("nur %s", "only %s"),
    chooseDungeon = tr("Dungeons", "Dungeons"),
    dungeonChoice = tr("%s (%d Quests)", "%s (%d quests)"),
    skipStep = tr("Schritt auslassen", "Leave out step"),
    skipQuest = tr("Quest auslassen", "Leave out quest"),
    skipWay = tr("Transport auslassen", "Leave out transport"),
    -- step window card
    allGoalsDone = tr("Alle Ziele erledigt", "All objectives done"),
    goalPlace = tr("Ort aufsuchen", "Go to the place"),
    goalVerb = tr("Ziel", "Objective"),
    goalUnknown = tr("Weiteres Ziel", "Another objective"),
    -- path window
    offPathCount = tr("Weitere Quests, nicht im Pfad (%d)", "Other quests, not in the path (%d)"),
    bringBack = tr("Zurückholen", "Take back"),
    -- minimap path and tooltip lines
    showMiniMap = tr("Pfad auf der Minikarte", "Path on the minimap"),
    showTooltips = tr("Questzeilen in Tooltips", "Quest lines in tooltips"),
    -- step window (thread design)
    levelNow = tr("Stufe %d, %d %%", "Level %d, %d%%"),
    levelIn = tr("Stufe %d in %s", "Level %d in %s"),
    levelRange = tr("Stufen %d–%d", "Levels %d–%d"),
    xpNow = tr("%s von %s EP, es fehlen %s", "%s of %s XP, %s missing"),
    xpGainMany = tr("Geschätzt: die nächsten %d Schritte bringen %d %%", "Estimate: the next %d steps bring %d%%"),
    xpGainOne = tr("Geschätzt: der nächste Schritt bringt %d %%", "Estimate: the next step brings %d%%"),
    forQuest = tr("%s für %s", "%s for %s"),
    stepsToLevelMany = tr("Geschätzt: %d Schritte bis Stufe %d, %s", "Estimate: %d steps to level %d, %s"),
    stepsToLevelOne = tr("Geschätzt: %d Schritt bis Stufe %d, %s", "Estimate: %d step to level %d, %s"),
    aboutMin = tr("etwa %d min", "about %d min"),
    aboutHours = tr("etwa %d:%02d h", "about %d:%02d h"),
    -- the card of the current step
    flyVerb = tr("Fliegen nach", "Fly to"),
    hearthVerb = tr("Ruhestein benutzen", "Use the hearthstone"),
    zeppelinVerb = tr("Zeppelin nach", "Zeppelin to"),
    shipVerb = tr("Schiff nach", "Ship to"),
    grindUntil = tr("bis Stufe %d, etwa %d Gegner", "until level %d, about %d enemies"),
    noPlace = tr("Ort unbekannt", "Place unknown"),
    groupQuest = tr("Gruppenquest", "Group quest"),
    dungeonQuest = tr("Dungeon-Quest", "Dungeon quest"),
    missingLevel = tr("Quest erst ab Stufe %d annehmbar", "Quest needs level %d"),
    logFull = tr("Questlog voll (%d/%d): erst abgeben oder abbrechen", "Quest log full (%d/%d): turn in or abandon first"),
    -- the groups of the step window
    near = tr("In der Nähe", "Nearby"),
    nextUp = tr("Danach", "Then"),
    afterAccept = tr("Nach der Annahme", "After accepting"),
    afterAcceptOne = tr("Nach der Annahme: %s", "After accepting: %s"),
    afterCombat = tr("Ändert sich nach dem Kampf", "Changes after combat"),
    itemFallback = tr("Gegenstand", "Item"),
    useOn = tr("Benutze %s an %s", "Use %s on %s"),
    useOne = tr("Benutze %s", "Use %s"),
    onTarget = tr("an %s", "on %s"),
    -- the list and the menu of the step window
    moreSteps = tr("Mehr Schritte", "More steps"),
    fewerSteps = tr("Weniger Schritte", "Fewer steps"),
    less = tr("Weniger", "Less"),
    stepsLeft = tr("Noch %d Schritte", "%d more steps"),
    wholePath = tr("Ganzer Pfad", "Whole path"),
    menu = tr("Menü", "Menu"),
    density = tr("Umfang", "Amount shown"),
    densityLong = tr("Umfang des Schrittfensters", "Amount in the step window"),
    compact = tr("Kompakt", "Compact"),
    standard = tr("Standard", "Standard"),
    detailed = tr("Detailliert", "Detailed"),
    moreTargets = tr("+%d weitere", "+%d more"),
    chance = tr("%d %%", "%d%%"),
    chanceAbout = tr("etwa %d %%", "about %d%%"),
    chanceTiny = tr("unter 1 %%", "under 1%%"),
    chanceKnown = tr("Dropchance: %s", "Drop chance: %s"),
    chanceGuess = tr("Dropchance geschätzt: %s", "Drop chance, estimated: %s"),
    chanceUnknown = tr("Dropchance unbekannt", "Drop chance unknown"),
    -- group (partners from ZENIAL Community)
    cardGroup = tr("Gruppe", "Group"),
    groupHints = tr("Zeigen, wer dieselben Quests hat (ZENIAL Community)", "Show who has the same quests (ZENIAL Community)"),
    partnerGrouped = tr("in deiner Gruppe", "in your group"),
    partnerBusy = tr("beschäftigt", "busy"),
    partnerNear = tr("im selben Gebiet", "in the same zone"),
    invite = tr("%s einladen", "Invite %s"),
    whisper = tr("%s anflüstern", "Whisper %s"),
    openCommunity = tr("In Community zeigen", "Show in Community"),
    -- undo and instances
    undoSkip = tr("Letztes Auslassen zurücknehmen", "Undo last skip"),
    hideInstances = tr("Schrittfenster in Instanzen ausblenden", "Hide the step window in instances"),
}
local L = NS.Labels

-- Why a quest is not in the path: code (Route offPath / World skipCode) -> text.
local REASONS = {
    level = tr("später (Queststufe %d)", "later (quest level %d)"),
    dungeon = tr("Dungeon-Quest", "Dungeon quest"),
    elite = tr("Gruppenquest", "Group quest"),
    prereq = tr("Vorquest fehlt: %s", "Needs %s first"),
    parent = tr("gehört zu %s", "part of %s"),
    excl = tr("geht nicht zusammen mit %s", "not together with %s"),
    outside = tr("führt aus dem Gebiet", "leads out of the region"),
    objective = tr("Ziel lässt sich nicht planen", "Objective cannot be planned"),
    slow = tr("langsamer als Gegner töten", "slower than killing enemies"),
    skipped = tr("ausgelassen", "left out"),
    region = tr("außerhalb des Gebiets", "outside the region"),
    needs = tr("braucht die ausgelassene Quest %s", "needs the left-out quest %s"),
    waits = tr("wartet auf %s", "waits for %s"),
    failed = tr("fehlgeschlagen: abbrechen und neu annehmen", "failed: abandon and accept it again"),
    skipStep = tr("Schritt ausgelassen: %s", "step left out: %s"),
    skipGrind = tr("ausgelassen", "left out"),
    waitStep = tr("wartet auf ausgelassenen Schritt: %s", "waits for a left-out step: %s"),
    logFull = tr("wartet, bis im Questlog Platz ist", "waits for room in the quest log"),
    nextRun = tr("beim nächsten Lauf", "on the next run"),
}

local T = {}
NS.Texts = T

local function dataName(rec)
    if not rec then return nil end
    if isGerman() and rec.de and rec.de ~= "" then return rec.de end
    return rec.n
end

function T.QuestName(qid)
    local title = NS.Adapter.QuestTitle(qid)
    if title then return title end
    local data = NS.Quest.Data()
    return dataName(data and data.quests[qid]) or ("#" .. qid)
end

function T.QuestLink(qid)
    local data = NS.Quest.Data()
    local rec = data and data.quests[qid]
    return NS.Adapter.QuestLink(qid, rec and rec.l or 0, T.QuestName(qid))
end

-- Name of a target {"n" | "o" | "i", id}.
function T.TargetName(target)
    if not target then return nil end
    local kind, id = target[1], target[2]
    if kind == "n" then
        local cached = NS.Adapter.NpcName(id)
        if cached then return cached end
    end
    local data = NS.Quest.Data()
    if not data then return nil end
    local list = kind == "n" and data.npcs or (kind == "o" and data.objects or data.items)
    return dataName(list and list[id])
end

-- Name of an item: the client's, else the data set's, else just "item".
function T.ItemName(id)
    local read = type(C_Item) == "table" and C_Item.GetItemNameByID
    if id and type(read) == "function" then
        local ok, name = pcall(read, id)
        if ok and not NS.Adapter.Secret(name) and type(name) == "string" and name ~= "" then return name end
    end
    return id and T.TargetName({"i", id}) or L.itemFallback
end

-- "Use Blackjack on Lazy Peon"; without a target (the item is used at a place) "Use Blackjack".
function T.UseItem(id, target)
    if not target then return string.format(L.useOne, T.ItemName(id)) end
    return string.format(L.useOn, T.ItemName(id), target)
end

-- What an objective is about: its creature, object or item; the item to use at a place; else the quest (a place to go to, a
-- creature that only counts and has no name for the player).
function T.ObjectiveName(step)
    local task = step.task
    return T.TargetName(task.target) or (task.useItem and T.ItemName(task.useItem)) or T.QuestName(step.quest)
end

-- Headline of a step: verb and quest (accept, turn in) or verb and target (objectives).
-- Name of a zone of the data set: the game's own map name (language of the client), else the data set's.
local function zoneName(zone)
    local data = NS.Quest.Data()
    local rec = data and data.zones[zone]
    if not rec then return tostring(zone) end
    local name = rec.m and NS.Adapter.MapName(rec.m)
    if name then return name end
    return NS.Text(rec.de or rec.n, rec.n) or tostring(zone)
end
T.ZoneName = zoneName

-- Verb of a step type (UI/StepView.lua V.Type).
local VERBS = {accept = L.accept, turnin = L.turnin, kill = L.kill, collect = L.collect, use = L.use, useitem = L.use,
    talk = L.talk, explore = L.explore, goal = L.goalVerb}
function T.Verb(kind) return VERBS[kind] or L.use end

function T.StepTitle(step)
    local task = step.task
    if step.kind == "R" then
        local tr = step.transport or {}
        return string.format(tr.kind == "z" and L.zeppelin or L.ship, zoneName(tr.to and tr.to.zone))
    end
    if step.kind == "G" then return string.format(L.grind, step.to) end
    if step.kind == "A" then
        if task.unit == "item" then return L.startItem .. ": " .. (T.TargetName(task.target) or T.QuestName(step.quest)) end
        return L.accept .. ": " .. T.QuestName(step.quest)
    elseif step.kind == "T" then
        return L.turnin .. ": " .. T.QuestName(step.quest)
    end
    local kind, text = NS.View.Type(step), nil
    if kind == "useitem" then text = T.UseItem(task.useItem, T.TargetName(task.target))
    else text = T.Verb(kind) .. ": " .. T.ObjectiveName(step) end
    if step.need and step.need > 1 then text = text .. string.format(" %d/%d", step.have or 0, step.need) end
    return text
end

-- A step as verb and name: "Collect", "Dark Wolf" (the quest is not part of it); a travel step has no verb.
function T.StepParts(step)
    local task = step.task
    if step.kind == "R" or step.kind == "G" then return nil, T.StepTitle(step) end
    if step.kind == "A" then
        if task.unit == "item" then return L.startItem, T.TargetName(task.target) or T.QuestName(step.quest) end
        return L.accept, T.QuestName(step.quest)
    elseif step.kind == "T" then
        return L.turnin, T.QuestName(step.quest)
    end
    return T.Verb(NS.View.Type(step)), T.ObjectiveName(step)
end

-- Second line: who (accept, turn in) or which quest (objectives).
function T.StepDetail(step)
    if step.kind == "R" then return step.site and string.format(L.departure, zoneName(step.site.zone)) or nil end
    if step.kind == "O" then return T.QuestName(step.quest) end
    if step.kind == "G" then
        local mob = T.TargetName(step.task.target)
        return mob and string.format(L.grindAt, mob, math.floor((step.kills or 0) + 0.5)) or nil
    end
    local who = step.site and step.site.who
    local name = who and T.TargetName(who)
    return name and string.format(L.at, name) or nil
end

local function flightName(service)
    local data = NS.Quest.Data()
    local rec = service and data and data.travel and data.travel.nodes[service.node]
    local name = dataName(rec) or (service and service.name) or "?"
    return (string.match(name, "^[^,]*"))
end
T.FlightName = flightName
function T.InnName(inn) return inn and (inn.npc and T.TargetName({"n", inn.npc}) or inn.name) or "?" end

-- Text of an event before a step (Route step.before), or nil for events that need no line.
function T.EventText(ev)
    if ev.e == "grind" then
        if ev.gap then return string.format(L.gap, ev.to) end
        local text = string.format(L.grind, ev.to)
        if ev.mob then
            local mob = T.TargetName({"n", tonumber(string.sub(ev.mob, 2))})
            if mob then text = text .. " (" .. string.format(L.grindAt, mob, math.floor((ev.kills or 0) + 0.5)) .. ")" end
        end
        return text
    elseif ev.e == "travel" and ev.flight then
        return string.format(L.fly, flightName(ev.flight[1]), flightName(ev.flight[2]))
    elseif ev.e == "hearth" then
        return string.format(L.hearth, T.TargetName({"n", ev.to.npc}) or ev.to.name)
    elseif ev.e == "flightpoint" then
        return string.format(L.flightpoint, flightName(ev.who))
    elseif ev.e == "bind" then
        return string.format(L.bind, T.TargetName({"n", ev.who.npc}) or ev.who.name)
    end
    return nil
end

-- Name of one objective of a quest (Q.Goals): the game's own line without its count while the quest is in the log, else the
-- creature, object or item of the data set.
function T.GoalName(goal, line)
    if line then
        local text = line:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", ""):gsub("^%d+%s*/%s*%d+%s+", "")
        if text ~= "" then return text end
    end
    if goal.useItem and not goal.target then return T.UseItem(goal.useItem) end
    return T.TargetName(goal.target) or (goal.act == "explore" and L.goalPlace) or L.goalUnknown
end

-- Why a quest is not in the path ({quest, code, arg} of Route offPath).
-- The path is empty only because the quest log has no place for the next accept: the text for it, else nil.
function T.FullLog(route)
    if not (route and route.deferred and #route.deferred > 0 and #route.steps == 0) then return nil end
    return string.format(L.logFull, route.logUsed or 0, route.logMax or 0)
end

function T.ReasonText(off)
    local text = REASONS[off.code] or off.code
    if off.code == "level" then return string.format(text, off.arg or 0) end
    if off.code == "skipGrind" then return text end
    if off.code == "waitStep" then
        local qid, kind, obj = NS.Route.ParseKey(off.arg or "")
        local world = NS.Quest.route and NS.Quest.route.world
        local task = qid and world and world.FindTask and world:FindTask(qid, kind, obj)
        return string.format(text, task and T.StepTitle({kind = kind, quest = qid, obj = obj, task = task}) or "?")
    end
    if off.code == "skipStep" then return string.format(text, T.StepTitle({kind = off.task.kind, quest = off.quest, task = off.task})) end
    if off.code == "needs" or off.code == "waits" or off.code == "prereq" or off.code == "parent" or off.code == "excl" then
        return string.format(text, off.arg and T.QuestName(off.arg) or "?")
    end
    return text
end
