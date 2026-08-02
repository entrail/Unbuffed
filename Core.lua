local ADDON_NAME, ns = ...

ns.version = C_AddOns.GetAddOnMetadata(ADDON_NAME, "Version")

-- Localization: all user-facing text goes through ns.L["English text"].
-- English is the key and the fallback; locale files can override entries later.
ns.L = setmetatable({}, { __index = function(_, key) return key end })

-- party-chat request sent when clicking an incoming-buff icon (US-23);
-- tags: {buff}/{spell} = buff name, {player} = a provider who has not
-- buffed me yet, {class} = provider class name
ns.DEFAULT_ASK = "Missing buff: {buff} - {player} rebuff me please?"

-- default offset of the attached container from PlayerFrame's TOPLEFT
-- (tuned in-game 2026-07-23; re-ticking Attach resets to it)
ns.ATTACH_DEFAULT_X, ns.ATTACH_DEFAULT_Y = 92, -22

local defaults = {
    askMessage = ns.DEFAULT_ASK,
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

-- Module hooks:
--   ns.OnInit(fn)  -> runs at ADDON_LOADED, after ns.db is ready
--   ns.OnLogin(fn) -> runs at PLAYER_LOGIN, when player info is reliable
local initCallbacks, loginCallbacks = {}, {}
function ns.OnInit(fn) table.insert(initCallbacks, fn) end
function ns.OnLogin(fn) table.insert(loginCallbacks, fn) end

-- run fn, surfacing errors in chat (script errors are usually disabled,
-- which turns any bug into a silent no-op - unacceptable while debugging).
-- Consecutive identical errors print once (the 1 s ticker would spam).
local lastError
function ns.Safecall(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and err ~= lastError then
        lastError = err
        print("|cffff5555Unbuffed error:|r " .. tostring(err))
    end
    return ok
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
        CopyDefaults(defaults, UnbuffedDB)
        -- default ask message changed 2026-07-23; upgrade untouched copies
        if UnbuffedDB.askMessage == "Missing buff: {buff} - can someone rebuff me please?" then
            UnbuffedDB.askMessage = ns.DEFAULT_ASK
        end
        -- one-time: cfg.track default flipped to ON ("no setup needed",
        -- 2026-07-23); clear the auto-written false values (mutex buffs
        -- stay opt-in via ns.IsTracked)
        if not UnbuffedDB.trackDefaultMigrated then
            UnbuffedDB.trackDefaultMigrated = true
            for _, classDB in pairs(UnbuffedDB.classes or {}) do
                for _, cfg in pairs(classDB.buffs or {}) do
                    if cfg.track == false then cfg.track = nil end
                end
            end
        end
        -- one-time: cfg.group default flipped to ON (nil = on); clear the
        -- auto-written false values from the feature's first hours
        if not UnbuffedDB.groupDefaultMigrated then
            UnbuffedDB.groupDefaultMigrated = true
            for _, classDB in pairs(UnbuffedDB.classes or {}) do
                for _, cfg in pairs(classDB.buffs or {}) do
                    if cfg.group == false then cfg.group = nil end
                end
            end
        end
        ns.db = UnbuffedDB
        for _, fn in ipairs(initCallbacks) do ns.Safecall(fn) end
    elseif event == "PLAYER_LOGIN" then
        ns.playerClass = select(2, UnitClass("player")) -- locale-independent token
        ns.playerFaction = UnitFactionGroup and UnitFactionGroup("player") or "Alliance"
        ns.isTBC = (WOW_PROJECT_ID == (WOW_PROJECT_BURNING_CRUSADE_CLASSIC or 5))
        for _, fn in ipairs(loginCallbacks) do ns.Safecall(fn) end
    end
end)
