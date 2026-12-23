local ADDON_NAME, ns = ...

ns.version = C_AddOns.GetAddOnMetadata(ADDON_NAME, "Version")

-- Localization: all user-facing text goes through ns.L["English text"].
-- English is the key and the fallback; locale files can override entries later.
ns.L = setmetatable({}, { __index = function(_, key) return key end })

-- party-chat request sent when clicking an incoming-buff icon (US-23);
-- tags: {buff}/{spell} = buff name, {player} = a provider who has not
-- buffed me yet, {class} = provider class name, {time} = time left
ns.DEFAULT_ASK = "Missing buff: {buff} - {player} rebuff me please?"
-- the softer variant sent while the clicked buff is STILL UP but about to
-- run out - claiming "missing" there was plain wrong (feedback 2026-08-28)
ns.DEFAULT_ASK_EXPIRING = "{buff} runs out in {time} - {player} rebuff me please?"

-- default offset of the attached container from PlayerFrame's TOPLEFT
-- (tuned in-game 2026-07-23; re-ticking Attach resets to it)
ns.ATTACH_DEFAULT_X, ns.ATTACH_DEFAULT_Y = 92, -22

local defaults = {
    askMessage = ns.DEFAULT_ASK,
    askMessageExpiring = ns.DEFAULT_ASK_EXPIRING,
    -- US-57: what the bars may do WHILE FIGHTING. Both default ON - topping
    -- yourself up mid-pull is half the point of a clickable bar - and exist
    -- for people who would rather not risk a misclick while tanking.
    combatCast = true,    -- click an icon to cast in combat
    combatDismiss = true, -- right-click dismiss menu in combat
    container = {
        point = "CENTER", x = 0, y = -120, -- anchor relative to UIParent center
        grow = "RIGHT",                    -- RIGHT / LEFT / UP / DOWN
        size = 40,                         -- icon size in pixels
        spacing = 4,                       -- gap between icons
        -- "player" = stick to PlayerFrame (the default); false = free.
        -- Offset is drag-adjustable while unlocked.
        attach = "player",
        attachX = ns.ATTACH_DEFAULT_X,
        attachY = ns.ATTACH_DEFAULT_Y,
    },
    -- per-party-member bars showing MY buffs missing on them (US-40)
    groupBars = {
        attach = false,   -- true: anchor each bar to its party unit frame
        attachX = 4,      -- shared offset (bar LEFT from frame RIGHT),
        attachY = 0,      -- used while linked; dragging any bar adjusts it
        linked = false,   -- dragging one bar moves all together
        attachOffsets = {}, -- [i] = {x,y} per-bar offsets (attach, unlinked)
        positions = {},   -- [i] = {point,x,y} free positions per bar
    },
    -- recorded geometry of the REAL party frames (seen while grouped);
    -- dummy frames reproduce it so solo positioning matches reality
    partyFrameGeom = {},
    -- per class token: buffs[entryKey] = { track, bounce, combat, warn },
    -- durCache[entryKey] = last aura duration seen at runtime (heals data drift)
    classes = {},
}
ns.GROUPBAR_DEFAULT_X, ns.GROUPBAR_DEFAULT_Y = 4, 0

local function CopyDefaults(src, dst)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            CopyDefaults(v, dst[k])
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

local function DeepCopy(src)
    local dst = {}
    for k, v in pairs(src) do
        dst[k] = type(v) == "table" and DeepCopy(v) or v
    end
    return dst
end

------------------------------------------------------------------------
-- profiles: ONE account-wide config by default (chars should match), a
-- character can opt into its own copy instead.
--   UnbuffedDB = { profileVersion, global = <profile>,
--                  chars = { ["Name - Realm"] = { enabled, profile } } }
-- ns.db always points at the ACTIVE profile; nothing else changes - every
-- module keeps reading ns.db.* live, so switching is just repointing it.
------------------------------------------------------------------------

function ns.CharProfileActive()
    local c = UnbuffedDB and UnbuffedDB.chars and UnbuffedDB.chars[ns.charKey]
    return (c and c.enabled and c.profile) and true or false
end

-- re-render everything that was built from the old ns.db
function ns.ProfileChanged()
    if ns.ApplyContainerSettings then ns.ApplyContainerSettings() end
    if ns.ApplyGroupBarPositions then ns.ApplyGroupBarPositions() end
    if ns.RefreshTracker then ns.RefreshTracker() end
    if ns.RefreshWindowIfShown then ns.RefreshWindowIfShown() end
end

function ns.SetCharProfile(enabled)
    local c = UnbuffedDB.chars[ns.charKey]
    if enabled then
        if not c then c = {}; UnbuffedDB.chars[ns.charKey] = c end
        -- first enable seeds from what is active RIGHT NOW, so flipping
        -- the switch changes nothing visibly until the copies diverge
        if not c.profile then c.profile = DeepCopy(ns.db) end
        c.enabled = true
        ns.db = c.profile
    else
        if c then c.enabled = false end -- profile kept for re-enabling
        ns.db = UnbuffedDB.global
    end
    ns.ProfileChanged()
end

-- sorted "Name - Realm" keys holding a saved char profile, the current
-- character excluded (copying onto itself would be a no-op)
function ns.CharProfileList()
    local list = {}
    for key, c in pairs(UnbuffedDB.chars) do
        if c.profile and key ~= ns.charKey then list[#list + 1] = key end
    end
    table.sort(list)
    return list
end

-- overwrite the ACTIVE char profile with a copy of another character's
-- (sourceKey) or of the account-wide config (sourceKey = nil)
function ns.CopyProfileFrom(sourceKey)
    local c = UnbuffedDB.chars[ns.charKey]
    if not (c and c.enabled) then return end
    local src = sourceKey
        and (UnbuffedDB.chars[sourceKey] and UnbuffedDB.chars[sourceKey].profile)
        or (not sourceKey) and UnbuffedDB.global
    if not src then return end
    c.profile = DeepCopy(src)
    CopyDefaults(defaults, c.profile)
    ns.db = c.profile
    ns.ProfileChanged()
end

-- Module hooks:
--   ns.OnInit(fn)  -> runs at ADDON_LOADED, after ns.db is ready
--   ns.OnLogin(fn) -> runs at PLAYER_LOGIN, when player info is reliable
local initCallbacks, loginCallbacks = {}, {}
function ns.OnInit(fn) table.insert(initCallbacks, fn) end
function ns.OnLogin(fn) table.insert(loginCallbacks, fn) end

-- run fn, surfacing errors in chat (script errors are usually disabled,
-- which turns any bug into a silent no-op - unacceptable while debugging).
-- Consecutive identical errors print once (the 1 s ticker would spam).
-- Every distinct error is also kept, with its stack, in
-- UnbuffedDB.errorLog (account-wide, outside the profiles) so a bug report
-- can be read straight from SavedVariables; /unbuffed errors lists it.
local lastError
local ERROR_LOG_MAX = 20

local function LogError(err, stack)
    if type(UnbuffedDB) ~= "table" then return end
    local log = UnbuffedDB.errorLog
    if type(log) ~= "table" then log = {}; UnbuffedDB.errorLog = log end
    local msg = tostring(err)
    for _, e in ipairs(log) do
        if e.msg == msg then
            e.count = (e.count or 1) + 1
            e.last = date and date("%Y-%m-%d %H:%M:%S") or nil
            return
        end
    end
    table.insert(log, {
        msg = msg, stack = stack, count = 1,
        first = date and date("%Y-%m-%d %H:%M:%S") or nil,
        version = ns.version, client = select(4, GetBuildInfo()),
    })
    while #log > ERROR_LOG_MAX do table.remove(log, 1) end
end

-- Diagnostics log (/unbuffed cdebug, adebug): an addon cannot write files,
-- but SavedVariables are written on /reload and logout - so the lines go
-- to UnbuffedDB.debugLog (account-wide, newest last, capped) instead of
-- flooding the chat, and a bug report is read straight from the file.
local DEBUG_LOG_MAX = 500

function ns.DebugLog(line)
    if type(UnbuffedDB) ~= "table" then return end
    local log = UnbuffedDB.debugLog
    if type(log) ~= "table" then log = {}; UnbuffedDB.debugLog = log end
    local stamp = date and date("%H:%M:%S") or string.format("%.1f", GetTime())
    local fight = (ns.inCombat or (InCombatLockdown and InCombatLockdown())) and " [combat]" or ""
    log[#log + 1] = stamp .. fight .. " " .. tostring(line)
    while #log > DEBUG_LOG_MAX do table.remove(log, 1) end
end

local function ErrorHandler(err)
    -- a secret value in an error message would throw again on tostring
    if issecretvalue and issecretvalue(err) then err = "<secret value>" end
    local stack = debugstack and debugstack(2, 12, 0) or nil
    return { err = err, stack = stack }
end

function ns.Safecall(fn, ...)
    -- Lua 5.1 xpcall passes no arguments: wrap only when there are some
    -- (the 1 s ticker calls with none)
    local ok, res
    local n = select("#", ...)
    if n == 0 then
        ok, res = xpcall(fn, ErrorHandler)
    else
        local args = { ... }
        ok, res = xpcall(function() return fn(unpack(args, 1, n)) end, ErrorHandler)
    end
    if not ok then
        local err = type(res) == "table" and res.err or res
        LogError(err, type(res) == "table" and res.stack or nil)
        if err ~= lastError then
            lastError = err
            print("|cffff5555Unbuffed error:|r " .. tostring(err))
        end
    end
    return ok
end

-- Click-to-cast rests on secure buttons, and those may only be created,
-- moved and re-armed out of combat - which is the ONLY reason icons are
-- pinned to fixed slots for the length of a fight (a buff coming back
-- leaves a gap instead of the row closing up). With clicking off nothing
-- protected is left: icons are plain display, always pack from the first
-- position and grow in the configured direction, in combat too.
--   WoW Forever: ALWAYS display only. Its Retail-engine addon rules made
--   click-to-cast unreliable (user decision 2026-11-22: no click option
--   there at all, not even the opt-in), so no secure button is ever built.
--   Era / TBC: ns.db.clickable = true / false is the explicit choice
--   (/unbuffed clicks), nil = on.
function ns.ClicksEnabled()
    if ns.isForever then return false end
    local choice = ns.db and ns.db.clickable
    if choice == nil then return true end
    return choice and true or false
end

-- US-57 combat click rules. nil = on, so saves from before the options
-- existed keep the permissive default.
function ns.CombatCastAllowed() return ns.db.combatCast ~= false end
function ns.CombatDismissAllowed() return ns.db.combatDismiss ~= false end

-- ... and whether a click may do it RIGHT NOW
function ns.CastAllowedNow()
    return ns.CombatCastAllowed() or not InCombatLockdown()
end
function ns.DismissAllowedNow()
    return ns.CombatDismissAllowed() or not InCombatLockdown()
end

-- class-scoped config access (settings shared by all characters of a class)
function ns.ClassDB()
    local class = ns.playerClass or "UNKNOWN"
    local db = ns.db.classes[class]
    if not db then
        db = { buffs = {}, durCache = {}, lastActive = {} }
        ns.db.classes[class] = db
    end
    db.buffs = db.buffs or {}
    db.durCache = db.durCache or {}
    db.lastActive = db.lastActive or {} -- [entryKey] = member line id last seen active
    return db
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        self:UnregisterEvent("ADDON_LOADED")
        UnbuffedDB = UnbuffedDB or {}
        if not UnbuffedDB.profileVersion then
            -- pre-profile saves ARE the account-wide profile: every legacy
            -- top-level key moves down into .global unchanged
            local global = {}
            for k, v in pairs(UnbuffedDB) do global[k] = v end
            UnbuffedDB = { profileVersion = 1, global = global, chars = {} }
        end
        UnbuffedDB.chars = UnbuffedDB.chars or {}

        local function MigrateProfile(p)
            CopyDefaults(defaults, p)
            -- default ask message changed 2026-07-23; upgrade untouched copies
            if p.askMessage == "Missing buff: {buff} - can someone rebuff me please?" then
                p.askMessage = ns.DEFAULT_ASK
            end
            -- one-time: cfg.track default flipped to ON ("no setup needed",
            -- 2026-07-23); clear the auto-written false values (mutex buffs
            -- stay opt-in via ns.IsTracked)
            if not p.trackDefaultMigrated then
                p.trackDefaultMigrated = true
                for _, classDB in pairs(p.classes or {}) do
                    for _, cfg in pairs(classDB.buffs or {}) do
                        if cfg.track == false then cfg.track = nil end
                    end
                end
            end
            -- one-time: cfg.group default flipped to ON (nil = on); clear the
            -- auto-written false values from the feature's first hours
            if not p.groupDefaultMigrated then
                p.groupDefaultMigrated = true
                for _, classDB in pairs(p.classes or {}) do
                    for _, cfg in pairs(classDB.buffs or {}) do
                        if cfg.group == false then cfg.group = nil end
                    end
                end
            end
        end
        MigrateProfile(UnbuffedDB.global)
        for _, c in pairs(UnbuffedDB.chars) do
            if c.profile then MigrateProfile(c.profile) end
        end

        -- name + realm are reliable at our own ADDON_LOADED (AceDB relies
        -- on the same); the guards cover headless boots only
        ns.charKey = (UnitName and UnitName("player") or "?") .. " - "
            .. (GetRealmName and GetRealmName() or "")
        local own = UnbuffedDB.chars[ns.charKey]
        ns.db = (own and own.enabled and own.profile) or UnbuffedDB.global
        for _, fn in ipairs(initCallbacks) do ns.Safecall(fn) end
    elseif event == "PLAYER_LOGIN" then
        ns.playerClass = select(2, UnitClass("player")) -- locale-independent token
        ns.playerFaction = UnitFactionGroup and UnitFactionGroup("player") or "Alliance"
        ns.isTBC = (WOW_PROJECT_ID == (WOW_PROJECT_BURNING_CRUSADE_CLASSIC or 5))
        for _, fn in ipairs(loginCallbacks) do ns.Safecall(fn) end
    end
end)
