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
-- which mouse edges a button listens to ("AnyUp" alone never casts on the
-- Retail engine while it acts on key-down)
function frameMethods.RegisterForClicks(self, ...) self.__clicks = { ... } end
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
        outOfRange = {},  -- ["party1"] = true: beyond the buff spell's range
        unitAlias = {},
        roles = {},       -- ["player"|"partyN"] = "TANK"/"HEALER"/"DAMAGER" (nil = "NONE")   -- ["target"|"mouseover"] = "player"/"partyN"/"stranger"/"enemy"
        faction = "Alliance",
        now = 1000,
        combat = false,
        inInstance = false,
        unitRange = {},   -- ["party1"] = false: member out of range (default in)
        unitPhased = {},  -- ["party1"] = true: different phase (not in my instance)
        unitMap = {},     -- ["party1"] = 1429: uiMap id (false = no map); default = mine
        mapGroups = {},   -- [uiMapID] = map group id (multi-floor dungeons)
        -- US-54 weapon temp enchants
        inventory = {},      -- [16]/[17] = equipped item id
        items = {},          -- [itemID] = { name=, equipLoc=, ... }
        bags = {},           -- ordered item ids "in bag 0" (poison macro scan)
        weaponEnchants = {}, -- mh/oh = { remainingMs=, charges=, enchantID= }
        -- minimap tracking list (C_Minimap): { {name=, spellID=, active=}, ... }
        tracking = {},
        -- Forever: spells on the spellbook's Professions page (names), slots
        -- right after the skill-line items, handed out by GetProfessionInfo
        professionSpells = {},
        playerSpells = {}, -- [spellID] = true: IsPlayerSpell
    }
    M.IsPlayerSpell = function(id) return M.state.playerSpells[id] or false end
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
    -- Classic Era with all six returns of the live client: version, build,
    -- date, Interface number, localized version, build type. The 4th
    -- (Interface number) is what tells Forever apart.
    M.GetBuildInfo = function() return "1.15.9", "70003", "Sep 1 2026", 11509, "Version 1.15.9", "Release" end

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
    -- target / mouseover tokens point at another unit (state.unitAlias);
    -- "stranger" = a friendly player outside the group, "enemy" = a mob
    local function Resolve(unit) return M.state.unitAlias[unit] or unit end
    -- legacy range check by spell NAME: 1 in range, 0 out of range
    M.IsSpellInRange = function(name, unit)
        if not name then return nil end
        return M.state.outOfRange[unit] and 0 or 1
    end
    M.UnitCanAssist = function(_, unit)
        unit = Resolve(unit)
        if unit == "enemy" then return false end
        return M.UnitExists(unit)
    end
    M.UnitExists = function(unit)
        unit = Resolve(unit)
        if unit == "player" or unit == "stranger" or unit == "enemy" then return true end
        local i = tostring(unit):match("^party(%d)$")
        return (i and M.state.party[tonumber(i)]) and true or false
    end
    M.IsInGroup = function() return #M.state.party > 0 or M.state.inRaid == true end
    M.IsInRaid = function() return M.state.inRaid == true end
    M.UnitGroupRolesAssigned = function(unit)
        if M.state.rolesSecret then return M.SECRET end
        return M.state.roles[unit] or "NONE"
    end
    M.UnitFactionGroup = function() return M.state.faction end
    M.SendChatMessage = function(msg, channel)
        table.insert(M.__chat, { msg = msg, channel = channel })
    end
    M.InCombatLockdown = function() return M.state.combat end
    M.C_Minimap = {
        GetNumTrackingTypes = function() return #M.state.tracking end,
        GetTrackingInfo = function(i)
            local t = M.state.tracking[i]
            if not t then return nil end
            return { name = t.name, texture = 1, active = t.active and true or false,
                     type = "spell", subType = 0, spellID = t.spellID }
        end,
    }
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
    -- party member maps reach the client at any distance; UnitPhaseReason
    -- does NOT report "still outside the dungeon" - only the map tells
    M.C_Map = {
        GetBestMapForUnit = function(unit)
            local m = M.state.unitMap[unit]
            if m == false then return nil end
            if m ~= nil then return m end
            if unit ~= "player" and M.state.unitMap.player ~= nil then
                return M.C_Map.GetBestMapForUnit("player")
            end
            return M.state.inInstance and 1581 or 1429
        end,
        GetMapGroupID = function(id) return M.state.mapGroups[id] end,
        -- map pins: state.unitMapYards[unit] = yards east of the player
        -- (nil = no position, like an unknown unit); player at 0
        GetPlayerMapPosition = function(_, unit)
            local yd = unit == "player" and 0 or (M.state.unitMapYards and M.state.unitMapYards[unit])
            if yd == nil then return nil end
            return { x = yd / 1000, y = 0.5 }
        end,
        GetWorldPosFromMapPos = function(_, pos)
            return 0, { x = pos.x * 1000, y = pos.y * 1000 }
        end,
    }
    -- UnitPosition: state.unitYards[unit] = yards from the player
    -- (nil = no answer for that unit)
    M.UnitPosition = function(unit)
        if unit == "player" then return 0, 0, 0, 0 end
        local yd = M.state.unitYards and M.state.unitYards[unit]
        if yd == nil then return nil end
        return 0, yd, 0, 0
    end

    M.GetNumSpellTabs = function() return 1 end
    M.GetSpellTabInfo = function() return "Tab", "icon", 0, #M.state.spellbook end
    M.GetSpellBookItemName = function(i) return M.state.spellbook[i] end
    M.GetSpellInfo = function(id) return M.state.spellNames[id] end
    M.GetSpellTexture = function(id) return "tex:" .. tostring(id) end
    -- chat link like the live client builds it; nil for an unknown id
    local function spellLink(id)
        local name = M.state.spellNames[id]
        if not name then return nil end
        return "|cff71d5ff|Hspell:" .. id .. ":0|h[" .. name .. "]|h|r"
    end
    M.__spellLink = spellLink
    M.GetSpellLink = function(id) return spellLink(id) end

    -- US-54: weapon temp enchants + the inventory/item lookups gating them.
    -- Expirations are REMAINING milliseconds, like the live API.
    -- a slot holds one record or (Forever) a list of them; enchantType is an
    -- Enum.ItemEnchantType value (1 permanent / 2 temporary / 3 imbue,
    -- default temporary). The legacy global only ever sees type Temporary.
    local function slotEnchants(slot)
        local rec = M.state.weaponEnchants[slot]
        if not rec then return {} end
        return rec[1] and rec or { rec }
    end
    M.__slotEnchants = slotEnchants
    local function legacyEnchant(slot)
        for _, rec in ipairs(slotEnchants(slot)) do
            if (rec.enchantType or 2) == 2 then return rec end
        end
        return nil
    end
    M.GetWeaponEnchantInfo = function()
        local mh, oh = legacyEnchant("mh"), legacyEnchant("oh")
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
    -- one GUID per PERSON (derived from the name), so re-dealt party tokens
    -- are told apart like on the live client
    M.UnitGUID = function(unit)
        local name = M.UnitName(unit)
        return name and ("Player-1-" .. name) or nil
    end
    M.UnitName = function(unit)
        unit = Resolve(unit)
        if unit == "player" then return "Me" end
        if unit == "stranger" then return "Stranger" end
        if unit == "enemy" then return "Mob" end
        local i = tostring(unit):match("^party(%d)$")
        if i and M.state.party[tonumber(i)] then
            return (M.state.partyNames and M.state.partyNames[tonumber(i)]) or ("Party" .. i)
        end
        return nil
    end

    -- --------------------------------------------------- WoW Forever
    -- Call from a boot setup() to turn this mock into the Forever client:
    -- the Retail 12.x API surface as measured in-game on 2026-09-18
    -- (tools/ForeverProbe). The classic spell / aura / spellbook / item
    -- globals are GONE, their C_ twins return tables, and while
    -- state.aurasSecret is set (= any combat on the live client) a read by
    -- index THROWS and a read by name returns a plain nil although the
    -- buff is up.
    --   state.spellbook entries may be tables there:
    --     { name =, itemType = (1 spell / 2 FUTURE spell / 4 flyout),
    --       isPassive =, subName = }
    function M.UseForeverAPI()
        local legacyInstant, legacyInfo = M.GetItemInfoInstant, M.GetItemInfo
        for _, gone in ipairs({ "GetNumSpellTabs", "GetSpellTabInfo", "GetSpellBookItemName",
            "GetSpellInfo", "GetSpellTexture", "GetSpellLink", "UnitBuff", "GetItemInfo", "GetItemInfoInstant" }) do
            M[gone] = nil
        end
        -- project constants of the live client (build 1.60.1.70170+):
        -- MAINLINE = 1 / CLASSIC = 2 on every game type, the camelot game
        -- type adds WOW_PROJECT_CAMELOT = 18 and sets WOW_PROJECT_ID to it;
        -- no BURNING_CRUSADE_CLASSIC. Builds up to 70124 reported ID 1.
        M.WOW_PROJECT_MAINLINE = 1
        M.WOW_PROJECT_CLASSIC = 2
        M.WOW_PROJECT_BURNING_CRUSADE_CLASSIC = nil
        M.WOW_PROJECT_CAMELOT = 18
        M.WOW_PROJECT_ID = 18
        M.GetBuildInfo = function() return "1.60.1", "70205", "Oct 2 2026", 16001, "Version 1.60.1", "Release" end
        M.Enum = {
            SpellBookSpellBank = { Player = 0, Pet = 1 },
            SpellBookItemType = { None = 0, Spell = 1, FutureSpell = 2, PetAction = 3, Flyout = 4 },
        }
        -- secret values are modelled as marked tables: any arithmetic or
        -- comparison on one errors, like the real thing
        M.SECRET = setmetatable({ __secret = true }, {
            __eq = function() error("attempt to compare a secret value", 2) end,
            __lt = function() error("attempt to compare a secret value", 2) end,
            __concat = function() error("attempt to concatenate a secret value", 2) end,
        })
        M.issecretvalue = function(v) return type(v) == "table" and rawget(v, "__secret") == true end
        M.C_Secrets = {
            ShouldAurasBeSecret = function() return M.state.aurasSecret and true or false end,
        }
        M.C_Spell = {
            GetSpellName = function(id) return M.state.spellNames[id] end,
            GetSpellTexture = function(id) return "tex:" .. tostring(id) end,
            GetSpellLink = function(id) return M.__spellLink(id) end,
            IsSpellInRange = function(id, unit)
                if M.state.rangeSecret then return M.SECRET end
                return not M.state.outOfRange[unit]
            end,
        }
        M.IsSpellInRange = nil -- Retail engine: C_Spell only
        -- a book entry's spell id: explicit, else the LOWEST id carrying its
        -- name in state.spellNames - so a test can add a same-named hidden
        -- proc spell under a higher id and it stays out of the book
        local function idByName(name)
            local best
            for id, n in pairs(M.state.spellNames) do
                if n == name and (not best or id < best) then best = id end
            end
            return best
        end
        local function bookItem(i)
            local e = M.state.spellbook[i]
            if not e and i > #M.state.spellbook then
                e = M.state.professionSpells[i - #M.state.spellbook]
            end
            if type(e) == "string" then e = { name = e } end
            if not e then return nil end
            return { name = e.name, itemType = e.itemType, isPassive = e.isPassive,
                subName = e.subName, spellID = e.spellID or idByName(e.name) }
        end
        -- one profession (index 1) owning the professionSpells slots
        M.GetProfessions = function()
            if #M.state.professionSpells > 0 then return 1 end
        end
        M.GetProfessionInfo = function(index)
            assert(index == 1, "unknown profession index " .. tostring(index))
            return "Mining", "icon", 1, 75, #M.state.professionSpells, #M.state.spellbook, 186
        end
        M.C_SpellBook = {
            GetNumSpellBookSkillLines = function() return 1 end,
            GetSpellBookSkillLineInfo = function()
                return { name = "Tab", itemIndexOffset = 0, numSpellBookItems = #M.state.spellbook,
                    shouldHide = false, offSpecID = 0 }
            end,
            GetSpellBookItemInfo = function(i, bank)
                assert(bank == 0, "spell bank enum expected, got " .. tostring(bank))
                local e = bookItem(i)
                if not e then return nil end
                return { name = e.name, itemType = e.itemType or 1, isPassive = e.isPassive or false,
                    isOffSpec = false, spellID = e.spellID }
            end,
            GetSpellBookItemName = function(i, bank)
                assert(bank == 0, "spell bank enum expected, got " .. tostring(bank))
                local e = bookItem(i)
                if not e then return nil end
                return e.name, e.subName or ""
            end,
        }
        -- Aura secrecy is PER AURA on the live client (build 71037 docs):
        -- in combat (state.aurasSecret) every buff is secret unless its
        -- record says neverSecret; out of combat only alwaysSecret records
        -- are. A secret aura comes back as a secret TABLE (indexing it
        -- throws, canaccesstable says no) - or, with record.secretFields,
        -- as a plain table of secret values. Instance ids are plain numbers
        -- (stable per record) unless state.instanceIDsSecret.
        local function buffList(unit)
            return (unit == nil or unit == "player") and M.state.buffs
                or M.state.unitBuffs[unit] or {}
        end
        M.__nextAuraID = M.__nextAuraID or 100
        local function instanceID(b)
            if not b.auraInstanceID then
                M.__nextAuraID = M.__nextAuraID + 1
                b.auraInstanceID = M.__nextAuraID
            end
            return b.auraInstanceID
        end
        local function secretNow(b)
            if b.alwaysSecret then return true end
            return M.state.aurasSecret and not b.neverSecret or false
        end
        local SECRET_TABLE_MT = { __index = function() error("attempt to index a secret table", 2) end }
        local function auraData(b)
            if secretNow(b) then
                if b.secretFields then
                    return { name = M.SECRET, duration = M.SECRET, expirationTime = M.SECRET,
                        sourceUnit = M.SECRET, spellId = M.SECRET, auraInstanceID = instanceID(b) }
                end
                return setmetatable({ __secretTable = true }, SECRET_TABLE_MT)
            end
            return { name = b.name, duration = b.duration or 0, expirationTime = b.expirationTime or 0,
                sourceUnit = b.source, spellId = b.spellId, auraInstanceID = instanceID(b) }
        end
        M.canaccesstable = function(t) return rawget(t, "__secretTable") == nil end
        M.C_Secrets.ShouldUnitAuraInstanceBeSecret = function(unit, id)
            for _, b in ipairs(buffList(unit)) do
                if b.auraInstanceID == id then return secretNow(b) end
            end
            return false
        end
        -- tests may break a single field's readability: record.timingSecret
        local function withTiming(b, data)
            if b.timingSecret and rawget(data, "__secretTable") == nil then
                data.duration, data.expirationTime = M.SECRET, M.SECRET
            end
            return data
        end
        M.C_UnitAuras = {
            GetUnitAuraInstanceIDs = function(unit, filter)
                assert(filter == "HELPFUL", "buff filter expected, got " .. tostring(filter))
                if M.state.instanceIDsSecret and M.state.aurasSecret then
                    return setmetatable({ __secretTable = true }, SECRET_TABLE_MT)
                end
                local ids = {}
                for _, b in ipairs(buffList(unit)) do ids[#ids + 1] = instanceID(b) end
                return ids
            end,
            GetAuraDataByAuraInstanceID = function(unit, id)
                for _, b in ipairs(buffList(unit)) do
                    if b.auraInstanceID == id then return withTiming(b, auraData(b)) end
                end
                return nil
            end,
            GetBuffDataByIndex = function(unit, i)
                if M.state.aurasSecret then
                    error("GetBuffDataByIndex(): Auras cannot be accessed when secret while tainted by 'Unbuffed'", 2)
                end
                local b = buffList(unit)[i]
                if not b then return nil end
                return withTiming(b, auraData(b))
            end,
            GetAuraDataBySpellName = function(unit, name)
                if M.state.aurasSecret then return nil end -- NOT "missing"!
                local list = (unit == nil or unit == "player") and M.state.buffs
                    or M.state.unitBuffs[unit] or {}
                for i, b in ipairs(list) do
                    if b.name == name then return { name = b.name, auraInstanceID = i } end
                end
                return nil
            end,
        }
        -- UnitInRange is tagged SecretReturns on the live build: addons
        -- only ever get secret values from it. UnitDistanceSquared stays
        -- plain (state.unitDistSq[unit], default 10 yd).
        M.UnitInRange = function() return M.SECRET, M.SECRET end
        M.UnitDistanceSquared = function(unit)
            local d = M.state.unitDistSq and M.state.unitDistSq[unit]
            return d or 100, true
        end
        M.Enum.WeaponSlot = { MainHand = 0, OffHand = 1, Ranged = 2 }
        M.Enum.ItemEnchantType = { None = 0, Permanent = 1, Temporary = 2, Imbue = 3 }
        M.C_Item = {
            GetItemInfoInstant = legacyInstant, GetItemInfo = legacyInfo,
            -- every enchant of the slot incl. the Imbue type the shaman
            -- imbues and rogue poisons use on Forever (spell effect 360)
            GetWeaponEnchantInfo = function(slotID)
                local slot = assert(({ [0] = "mh", [1] = "oh" })[slotID],
                    "weapon slot enum expected, got " .. tostring(slotID))
                local list = {}
                for _, rec in ipairs(M.__slotEnchants(slot)) do
                    list[#list + 1] = { hasEnchant = true, enchantType = rec.enchantType or 2,
                        timeLeft = rec.remainingMs or 0, charges = rec.charges or 0,
                        enchantID = rec.enchantID or 0, enchantIconID = 0 }
                end
                return list
            end,
        }
    end

    return M
end
