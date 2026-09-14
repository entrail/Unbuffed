-- Minimal-but-live WoW API mock set for headless Unbuffed tests (same
-- architecture as the sibling addons: frames KEEP their events/scripts so
-- tests drive the addon through the same paths the game uses).
--
-- Unbuffed-specific pieces:
--   * spellbook = ordered list of KNOWN spell names (GetSpellBookItemName)
--   * spellNames[id] -> localized name (GetSpellInfo); nil = unknown id
--   * buffs = ordered aura list for UnitBuff("player", i):
--       { name=, duration=, expirationTime= }
--   * now backs GetTime(); combat backs InCombatLockdown()
--   * C_Timer tickers collected in __tickers; RunTickers() flushes once

local M

-- generic UI object: Create* returns another object, any other Method()
-- is a no-op. Good enough for textures/fontstrings/animations.
local function newObj()
    local o = {}
    setmetatable(o, { __index = function(_, k)
        if type(k) == "string" and k:match("^Create") then
            return function() return newObj() end
        end
        if type(k) == "string" and k:match("^%u") then
            return function() end
        end
        return nil
    end })
    return o
end

local frameMethods = {}
function frameMethods.RegisterEvent(self, e) self.__events[e] = true end
function frameMethods.RegisterUnitEvent(self, e) self.__events[e] = true end
function frameMethods.UnregisterEvent(self, e) self.__events[e] = nil end
function frameMethods.UnregisterAllEvents(self) self.__events = {} end
function frameMethods.SetScript(self, k, fn) self.__scripts[k] = fn end
function frameMethods.GetScript(self, k) return self.__scripts[k] end

-- The client protects these methods on secure frames during combat lockdown
-- (EnableMouse joined Show/Hide/SetAttribute in a 1.15.x patch - the live
-- ADDON_ACTION_BLOCKED report of 2026-08). Erroring here keeps any code
-- path that still relies on the old loophole from ever passing the suite.
local function assertUnprotected(self, what)
    if self.__protected and M.state.combat then
        error("[ADDON_ACTION_BLOCKED] protected " .. what .. " in combat", 3)
    end
end

-- secure buttons are configured through attributes; keeping them lets tests
-- assert what a click would ACTUALLY cast
function frameMethods.SetAttribute(self, k, v)
    assertUnprotected(self, "SetAttribute")
    self.__attr[k] = v
end
function frameMethods.GetAttribute(self, k) return self.__attr[k] end
function frameMethods.Show(self) assertUnprotected(self, "Show"); self.__shown = true end
function frameMethods.Hide(self) assertUnprotected(self, "Hide"); self.__shown = false end
function frameMethods.SetShown(self, shown) if shown then self:Show() else self:Hide() end end
function frameMethods.IsShown(self) return self.__shown end
-- enough geometry for the secure click targets to place themselves over an
-- icon (they refuse to arm a slot with no on-screen rect)
function frameMethods.GetLeft(self) return self.__left or 0 end
function frameMethods.GetBottom(self) return self.__bottom or 0 end
function frameMethods.GetEffectiveScale() return 1 end
-- tests read __mouse to see what a click would hit; in combat only the
-- insecure blockers may still flip theirs
function frameMethods.EnableMouse(self, on)
    assertUnprotected(self, "EnableMouse")
    self.__mouse = on and true or false
end

local function newFrame(kind, name, parent, template)
    local f = {
        __kind = kind, __name = name, __parent = parent, __shown = true,
        __events = {}, __scripts = {}, __attr = {},
        -- frames from Secure* templates are protected on the live client
        __protected = (template and template:find("Secure")) and true or nil,
    }
    setmetatable(f, { __index = function(_, k)
        local m = frameMethods[k]
        if m then return m end
        if type(k) == "string" and k:match("^Create") then
            return function() return newObj() end
        end
        if type(k) == "string" and k:match("^%u") then
            return function() end
        end
        return nil
    end })
    table.insert(M.__frames, f)
    if name then M[name] = f end
    return f
end

return function()
    M = { __frames = {}, __tickers = {} }

    M.state = {
        class = "DRUID",
        spellbook = {},   -- ordered known spell names
        spellNames = {},  -- id -> name
        buffs = {},       -- { {name, duration, expirationTime}, ... }
        party = {},       -- class tokens of party1..4, e.g. { "MAGE" }
        race = "Human",   -- player raceFile token ("Scourge" = Undead!)
        partyRaces = {},  -- raceFile tokens of party1..4 (default "Human")
        unitBuffs = {},   -- ["party1"] = { {name,duration,expirationTime,source} }
        unitDead = {},    -- ["party1"] = true
        unitOffline = {}, -- ["party1"] = true
        unitFar = {},     -- ["party1"] = true: beyond aura visibility range
        faction = "Alliance",
        now = 1000,
        combat = false,
        inInstance = false,
        unitRange = {},   -- ["party1"] = false: member out of range (default in)
        unitPhased = {},  -- ["party1"] = true: different phase (not in my instance)
        -- US-54 weapon temp enchants
        inventory = {},      -- [16]/[17] = equipped item id
        items = {},          -- [itemID] = { name=, equipLoc=, ... }
        bags = {},           -- ordered item ids "in bag 0" (poison macro scan)
        weaponEnchants = {}, -- mh/oh = { remainingMs=, charges=, enchantID= }
    }
    M.__chat = {}         -- SendChatMessage capture: { {msg, channel}, ... }

    -- fire a frame event through all registered frames, like the client
    function M.Fire(event, ...)
        for _, f in ipairs(M.__frames) do
            if f.__events[event] and f.__scripts.OnEvent then
                f.__scripts.OnEvent(f, event, ...)
            end
        end
    end

    function M.RunTickers()
        for _, fn in ipairs(M.__tickers) do fn() end
    end

    -- ------------------------------------------------------------- API
    M.CreateFrame = function(kind, name, parent, template) return newFrame(kind, name, parent, template) end
    M.UIParent = newFrame("Frame", "UIParent")
    M.PlayerFrame = newFrame("Frame", "PlayerFrame")
    M.GameTooltip = newObj()
    M.UISpecialFrames = {}
    M.SlashCmdList = {}
    M.StaticPopupDialogs = {}
    M.tinsert = table.insert
    M.STANDARD_TEXT_FONT = "Fonts\\FRIZQT__.TTF"
    M.WOW_PROJECT_BURNING_CRUSADE_CLASSIC = 5
    M.WOW_PROJECT_ID = 2

    M.C_AddOns = { GetAddOnMetadata = function() return "test" end }
    M.C_Timer = {
        NewTicker = function(_, fn)
            table.insert(M.__tickers, fn)
            return newObj() -- ticker handle, like the real API
        end,
        After = function(_, fn) table.insert(M.__tickers, fn) end,
    }

    -- enough of the UIDropDownMenu API for BuildWindow to construct; menus
    -- stay closed in tests, so the init callbacks never need to run
    M.UIDropDownMenu_CreateInfo = function() return {} end
    M.UIDropDownMenu_Initialize = function(frame, fn) frame.__init = fn end
    M.UIDropDownMenu_AddButton = function() end
    M.UIDropDownMenu_SetWidth = function() end
    M.UIDropDownMenu_SetSelectedValue = function() end
    M.UIDropDownMenu_SetText = function() end
    M.ToggleDropDownMenu = function() end
    M.StaticPopup_Show = function() end

    -- locale guard at the top of every Locales/*.lua; tests override this
    -- in setup() (which runs BEFORE the files load) to boot a locale
    M.GetLocale = function() return "enUS" end

    M.UnitClass = function(unit)
        if unit == nil or unit == "player" then return "Localized", M.state.class end
        local i = tostring(unit):match("^party(%d)$")
        local token = i and M.state.party[tonumber(i)]
        if token then return "Localized", token end
        return nil
    end
    -- 2nd return = raceFile token, locale-independent like the live API
    -- (and "Scourge" for Undead there, never "Undead")
    M.UnitRace = function(unit)
        if unit == nil or unit == "player" then return "Localized", M.state.race end
        local i = tostring(unit):match("^party(%d)$")
        if i and M.state.party[tonumber(i)] then
            return "Localized", M.state.partyRaces[tonumber(i)] or "Human"
        end
        return nil
    end
    M.UnitExists = function(unit)
        if unit == "player" then return true end
        local i = tostring(unit):match("^party(%d)$")
        return (i and M.state.party[tonumber(i)]) and true or false
    end
    M.IsInGroup = function() return #M.state.party > 0 end
    M.UnitFactionGroup = function() return M.state.faction end
    M.SendChatMessage = function(msg, channel)
        table.insert(M.__chat, { msg = msg, channel = channel })
    end
    M.InCombatLockdown = function() return M.state.combat end
    M.GetTime = function() return M.state.now end
    M.IsInInstance = function()
        if M.state.inInstance then return true, "party" end
        return false, "none"
    end
    M.UnitInRange = function(unit)
        local r = M.state.unitRange
        if r and r[unit] ~= nil then return r[unit] and true or false, true end
        return true, true
    end
    -- Enum.PhaseReason.Phasing (0) for a member in another phase/instance,
    -- nil when in the same one - like the client (party frame swirl icon)
    M.UnitPhaseReason = function(unit)
        if M.state.unitPhased[unit] then return 0 end
        return nil
    end

    M.GetNumSpellTabs = function() return 1 end
    M.GetSpellTabInfo = function() return "Tab", "icon", 0, #M.state.spellbook end
    M.GetSpellBookItemName = function(i) return M.state.spellbook[i] end
    M.GetSpellInfo = function(id) return M.state.spellNames[id] end
    M.GetSpellTexture = function(id) return "tex:" .. tostring(id) end

    -- US-54: weapon temp enchants + the inventory/item lookups gating them.
    -- Expirations are REMAINING milliseconds, like the live API.
    M.GetWeaponEnchantInfo = function()
        local w = M.state.weaponEnchants
        local mh, oh = w.mh, w.oh
        return mh and true or false, mh and mh.remainingMs, mh and (mh.charges or 0), mh and mh.enchantID,
            oh and true or false, oh and oh.remainingMs, oh and (oh.charges or 0), oh and oh.enchantID
    end
    M.GetInventoryItemID = function(_, slot) return M.state.inventory[slot] end
    M.GetItemInfoInstant = function(id) -- local item DB: never nil for a valid id
        local it = M.state.items[id]
        if not it then return nil end
        return id, it.type or "Weapon", it.subType or "", it.equipLoc, it.icon or ("itex:" .. id)
    end
    M.GetItemInfo = function(id) -- server-cached: nil until the item was seen
        local it = M.state.items[id]
        if not it or it.uncached then return nil end
        return it.name or ("Item" .. id), "link", 1, 1, 1, it.type, it.subType,
            20, it.equipLoc, it.icon
    end
    M.C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and #M.state.bags or 0 end,
        GetContainerItemID = function(bag, slot)
            return bag == 0 and M.state.bags[slot] or nil
        end,
    }

    M.UnitBuff = function(unit, i)
        local list = (unit == nil or unit == "player") and M.state.buffs
            or M.state.unitBuffs[unit] or {}
        local b = list[i]
        if not b then return nil end
        -- b.source: caster unit token ("party1"), like the real 7th return
        return b.name, "icon", 1, nil, b.duration or 0, b.expirationTime or 0, b.source
    end
    M.UnitIsConnected = function(unit) return not M.state.unitOffline[unit] end
    M.UnitLevel = function(unit)
        if unit == "player" then return M.state.level or 60 end
        local i = tostring(unit):match("^party(%d)$")
        if i then return (M.state.partyLevels and M.state.partyLevels[tonumber(i)]) or 60 end
        return 0
    end
    M.UnitIsDeadOrGhost = function(unit) return M.state.unitDead[unit] or false end
    -- aura data exists only for VISIBLE units (~100 yd, same map); beyond
    -- that UnitBuff is empty, which the tracker must not read as "unbuffed"
    M.UnitIsVisible = function(unit)
        if unit == "player" then return true end
        return not M.state.unitFar[unit]
    end
    M.GetRealmName = function() return "Realm" end
    M.UnitName = function(unit)
        if unit == "player" then return "Me" end
        local i = tostring(unit):match("^party(%d)$")
        if i and M.state.party[tonumber(i)] then
            return (M.state.partyNames and M.state.partyNames[tonumber(i)]) or ("Party" .. i)
        end
        return nil
    end

    return M
end
