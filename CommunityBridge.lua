local _, NS = ...
-- Optional bridge to the quest interface of ZENIAL Community (ZenialCommunity.QuestShare, version 1). There is no TOC
-- dependency: without Community, or with another API version, everything here answers nil or empty and says nothing.
-- Every call into the other addon runs in pcall, and every answer is checked for its shape and copied; what does not
-- fit is dropped.
local B = {active = false}
NS.Community = B
local OWNER = "ZenialQuest"
local MAX_MATCHES, MAX_IDS, MAX_SUGGESTIONS, MAX_MEMBERS = 100, 256, 10, 4
local callbacks = {}

local function remote()
    local ok, found = pcall(function()
        local community = _G.ZenialCommunity
        if type(community) ~= "table" then return nil end
        local share = community.QuestShare
        if type(share) ~= "table" or share.API_VERSION ~= 1 then return nil end
        return share
    end)
    return ok and found or nil
end
-- ok, results...; false when the API or the function is missing or raised.
local function call(name, ...)
    local share = remote()
    if not share or type(share[name]) ~= "function" then return false end
    return pcall(share[name], ...)
end

local function text(v) return type(v) == "string" and #v > 0 and #v <= 128 end
local function whole(v, low, high) return type(v) == "number" and v == math.floor(v) and v >= low and v <= high end
local function ids(list)
    if type(list) ~= "table" or #list > MAX_IDS then return nil end
    local out = {}
    for i = 1, #list do
        if not whole(list[i], 1, 10000000) then return nil end
        out[i] = list[i]
    end
    for _ in pairs(list) do out[0] = (out[0] or 0) + 1 end
    if out[0] ~= #list then return nil end
    out[0] = nil
    return out
end
local function strings(list)
    if type(list) ~= "table" or #list < 1 or #list > MAX_MEMBERS then return nil end
    local out = {}
    for i = 1, #list do
        if not text(list[i]) then return nil end
        out[i] = list[i]
    end
    return out
end

local function listener(event)
    for _, fn in ipairs({unpack(callbacks)}) do pcall(fn, event) end
end
-- Idempotent. True when Community's interface is present and this addon listens to it.
local function connect()
    if B.active then return true end
    local share = remote()
    if not share or type(share.RegisterListener) ~= "function" then return false end
    local ok, registered = pcall(share.RegisterListener, OWNER, listener)
    if not ok or registered == false then return false end
    B.active = true
    return true
end
B.Connect = connect

-- True when the interface is there and Community has a fresh scan with sharing on.
function B.Available()
    local share = remote()
    if not share then return false end
    if #callbacks > 0 then connect() end
    local ok, ready = call("Ready")
    return ok and ready == true
end

-- {{key, name, classFile, level, status, free, inGroup, mapID, quests = {id, ...}}, ...} or {}.
local function partners(name, ...)
    local ok, list = call(name, ...)
    local out = {}
    if not ok or type(list) ~= "table" then return out end
    for i = 1, math.min(#list, MAX_MATCHES) do
        local m = list[i]
        local quests = type(m) == "table" and ids(m.quests)
        if quests and text(m.key) and text(m.name) and text(m.classFile) and whole(m.level, 0, 200) and text(m.status)
            and type(m.free) == "boolean" and type(m.inGroup) == "boolean" and whole(m.mapID, 0, 100000) then
            out[#out + 1] = {key = m.key, name = m.name, classFile = m.classFile, level = m.level, status = m.status,
                free = m.free, inGroup = m.inGroup, mapID = m.mapID, quests = quests}
        end
    end
    return out
end
function B.Matches() return partners("Matches") end
-- The same for partners who have one of these quests, also quests that are not in the own log yet. A Community without
-- the call only knows the own log.
function B.Holders(questIDs)
    local share = remote()
    if share and type(share.Holders) ~= "function" then return partners("Matches") end
    return partners("Holders", questIDs)
end

-- {{key, memberKeys, names, coverageIDs, intersectionIDs, coverageCount, intersectionCount, availableCount,
--   groupedCount, unavailableCount}, ...} or {}.
function B.Suggestions(maxMembers)
    if maxMembers ~= nil and not whole(maxMembers, 1, MAX_MEMBERS) then maxMembers = nil end
    local ok, list = call("Suggestions", maxMembers)
    local out = {}
    if not ok or type(list) ~= "table" then return out end
    for i = 1, math.min(#list, MAX_SUGGESTIONS) do
        local s = list[i]
        if type(s) == "table" then
            local keys, names = strings(s.memberKeys), strings(s.names)
            local covered, shared = ids(s.coverageIDs), ids(s.intersectionIDs)
            if keys and names and covered and shared and text(s.key) and whole(s.coverageCount, 0, MAX_IDS * MAX_MEMBERS)
                and whole(s.intersectionCount, 0, MAX_IDS) and whole(s.availableCount, 0, MAX_MEMBERS)
                and whole(s.groupedCount, 0, MAX_MEMBERS) and whole(s.unavailableCount, 0, MAX_MEMBERS) then
                out[#out + 1] = {key = s.key, memberKeys = keys, names = names, coverageIDs = covered, intersectionIDs = shared,
                    coverageCount = s.coverageCount, intersectionCount = s.intersectionCount, availableCount = s.availableCount,
                    groupedCount = s.groupedCount, unavailableCount = s.unavailableCount}
            end
        end
    end
    return out
end

-- true, or false and a reason that is only text.
local function yesNo(name, key, questID)
    if not text(key) or not whole(questID, 1, 10000000) then return false end
    local ok, result, reason = call(name, key, questID)
    if not ok then return false end
    if result == true then return true end
    return false, type(reason) == "string" and #reason <= 200 and reason or nil
end
function B.CanInvite(key, questID) return yesNo("CanInvite", key, questID) end
function B.Invite(key, questID) return yesNo("Invite", key, questID) end

function B.Whisper(key)
    if not text(key) then return false end
    local ok, result = call("Whisper", key)
    return ok and result == true
end
function B.Open(questID)
    if questID ~= nil and not whole(questID, 1, 10000000) then questID = nil end
    local ok, result = call("Open", questID)
    return ok and result == true
end

-- fn(event) after a new own scan or new partner data on Community's side (at most every 5 s there).
function B.OnChange(fn)
    if type(fn) ~= "function" then return false end
    for _, existing in ipairs(callbacks) do if existing == fn then return true end end
    callbacks[#callbacks + 1] = fn
    connect()
    return true
end
