local _, NS = ...
-- Automatic accept and turn-in, only for quests of the path and only when switched on (both off by default). Shift held
-- skips once. Never picks between rewards and never pays gold. Same flow as ZENIAL Utility's comfort helpers, which the
-- owner tested in Forever. ZENIAL Quest has the say (owner's word): while a switch here is on, Utility asks
-- ZenialQuest.HandlesQuests(step) and leaves that step to this module.
local Q = NS.Quest
local AutoQuest = {}
NS.AutoQuest = AutoQuest

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e = pcall(fn, ...)
    if ok then return a, b, c, d, e end
    return nil
end

local function on(key) return Q.db and Q.db.ui and Q.db.ui[key] == true end

local function wantAccept() return on("autoAccept") end
local function wantTurnIn() return on("autoTurnIn") end

-- For other ZENIAL addons: true while ZENIAL Quest accepts ("accept") or hands in ("turnIn") itself (switch on and a
-- path there; without a path the other addon keeps doing it).
local public = type(_G.ZenialQuest) == "table" and _G.ZenialQuest or {}
_G.ZenialQuest = public
function public.HandlesQuests(step)
    if Q.status ~= "ready" then return false end
    if step == "accept" then return wantAccept() end
    if step == "turnIn" then return wantTurnIn() end
    return false
end

-- Quests the path picks up ("A") and hands in ("T").
local function pathQuests(kind)
    local set = {}
    for _, step in ipairs(Q.Steps()) do
        if step.kind == kind and step.quest then set[step.quest] = true end
    end
    return set
end
AutoQuest.PathQuests = pathQuests

-- One conversation: each quest is answered once per step, whatever events the dialog repeats.
local seen, seenNpc, seenAt = {}, nil, 0
local function once(step, questID)
    local npc = call(_G.UnitGUID, "npc")
    if NS.Adapter.Secret(npc) then npc = nil end
    local now = tonumber(call(_G.GetTime)) or 0
    if npc ~= seenNpc or now - seenAt > 30 then seen = {} end
    seenNpc, seenAt = npc, now
    local key = step .. ":" .. tostring(questID)
    if seen[key] then return false end
    seen[key] = true
    return true
end

-- Whether the quest log has a place for one more. Asked before once(): a refused quest gets its try when a place is free.
local function hasRoom()
    local _, used = NS.Adapter.Log()
    return used < (NS.Adapter.LogMax() or NS.Route.LOG_MAX)
end

local function noGold() return (tonumber(call(_G.GetQuestMoneyToGet)) or 0) == 0 end

local function gossip()
    local api = _G.C_GossipInfo
    if not api then return end
    if wantTurnIn() then
        local hand = pathQuests("T")
        for _, quest in ipairs(call(api.GetActiveQuests) or {}) do
            if quest.isComplete and hand[quest.questID] and once("select", quest.questID) then
                return call(api.SelectActiveQuest, quest.questID)
            end
        end
    end
    if wantAccept() and hasRoom() then
        local take = pathQuests("A")
        for _, quest in ipairs(call(api.GetAvailableQuests) or {}) do
            if take[quest.questID] and once("offer", quest.questID) then
                return call(api.SelectAvailableQuest, quest.questID)
            end
        end
    end
end

local function greeting()
    if wantTurnIn() then
        local hand = pathQuests("T")
        for index = 1, tonumber(call(_G.GetNumActiveQuests)) or 0 do
            local _, complete = call(_G.GetActiveTitle, index)
            local questID = call(_G.GetActiveQuestID, index)
            if complete and questID and hand[questID] and once("select", questID) then
                return call(_G.SelectActiveQuest, index)
            end
        end
    end
    if wantAccept() and hasRoom() then
        local take = pathQuests("A")
        for index = 1, tonumber(call(_G.GetNumAvailableQuests)) or 0 do
            local questID = select(5, call(_G.GetAvailableQuestInfo, index))
            if questID and take[questID] and once("offer", questID) then
                return call(_G.SelectAvailableQuest, index)
            end
        end
    end
end

function AutoQuest.OnEvent(event, questID)
    if not Q.db or Q.status ~= "ready" then return end
    if call(_G.IsShiftKeyDown) == true then return end
    if event == "QUEST_TURNED_IN" then
        local suffix = ":" .. tostring(questID)
        for key in pairs(seen) do
            if key:sub(-#suffix) == suffix then seen[key] = nil end
        end
        return
    end
    if event == "GOSSIP_SHOW" then return gossip() end
    if event == "QUEST_GREETING" then return greeting() end
    local id = call(_G.GetQuestID)
    if not id then return end
    if event == "QUEST_DETAIL" then
        if wantAccept() and pathQuests("A")[id] and hasRoom() and once("accept", id) then call(_G.AcceptQuest) end
    elseif event == "QUEST_PROGRESS" then
        if wantTurnIn() and pathQuests("T")[id] and call(_G.IsQuestCompletable) == true and noGold()
            and once("progress", id) then call(_G.CompleteQuest) end
    elseif event == "QUEST_COMPLETE" then
        if wantTurnIn() and pathQuests("T")[id] and (tonumber(call(_G.GetNumQuestChoices)) or 0) <= 1 and noGold()
            and once("reward", id) then call(_G.GetQuestReward, 1) end
    end
end

local events = CreateFrame("Frame")
for _, name in ipairs({"QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "GOSSIP_SHOW", "QUEST_GREETING",
    "QUEST_TURNED_IN"}) do
    pcall(events.RegisterEvent, events, name)
end
events:SetScript("OnEvent", function(_, event, questID) AutoQuest.OnEvent(event, questID) end)
