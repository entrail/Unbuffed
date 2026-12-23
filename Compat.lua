local _, ns = ...

-- Compat.lua: the one place that knows which client we are on.
--
-- Unbuffed runs on two API families from one codebase:
--   * Classic Era 1.15 / TBC Anniversary 2.5 - the classic globals
--     (GetSpellInfo, UnitBuff, GetSpellTabInfo, ...)
--   * WoW Forever 1.60 (Interface 160xx) - the Retail 12.x engine,
--     recognized by that Interface number (see ns.isForever; its
--     WOW_PROJECT_ID moved from MAINLINE = 1 to CAMELOT = 18 in build
--     1.60.1.70170). It still has spell ranks and
--     the Vanilla spell ids, but every classic spell / aura / spellbook /
--     item global is GONE there (verified in-game 2026-09-18) and lives on
--     as C_Spell / C_UnitAuras / C_SpellBook / C_Item with table returns.
--     Survivors we rely on: UnitPhaseReason, UnitIsVisible,
--     UIDropDownMenu. UnitInRange survives but answers addons with
--     SECRET values only - see api.UnitNearby.
--     GetWeaponEnchantInfo survives too but is BLIND to Forever's imbues -
--     see api.GetWeaponEnchant.
--
-- Feature files never call a spell, aura or spellbook API directly;
-- everything goes through ns.api, so a client difference is a one-line
-- change here. The BRANCH is picked by feature (does the legacy global
-- exist?), not by flavor, so a Classic client that loses a global later
-- degrades to the C_ path by itself. The globals themselves are looked up
-- at call time.
--
-- Forever also carries Retail's "secret values": while
-- C_Secrets.ShouldAurasBeSecret() is true (any combat), reading an aura by
-- index THROWS and reading it by name or spell id returns a plain nil even
-- though the buff is up. nil is NOT "missing" there - see api.AurasSecret
-- and the frozen-snapshot logic in Tracker.lua.

local api = {}
ns.api = api

------------------------------------------------------------------------
-- flavor
------------------------------------------------------------------------

-- read at load time so BuffData / Tracker can branch on it immediately;
-- ns.isTBC keeps being set at PLAYER_LOGIN by Core.lua.
-- Forever owns the Interface band 16000-19999 (Classic Era 115xx, TBC
-- Anniversary 205xx, Retail 12xxxx). Second signal: its own project id
-- (WOW_PROJECT_CAMELOT = 18 since build 70170; the literal survives a
-- rename of the constant). Never test WOW_PROJECT_MAINLINE - Forever
-- builds up to 70124 reported it, 70170+ do not.
local tocVersion = select(4, GetBuildInfo()) or 0
ns.isForever = (tocVersion >= 16000 and tocVersion < 20000)
    or WOW_PROJECT_ID == (WOW_PROJECT_CAMELOT or 18)

------------------------------------------------------------------------
-- spells
------------------------------------------------------------------------

if GetSpellInfo then
    -- localized name; nil for an id this client does not know
    function api.GetSpellName(spellID)
        return (GetSpellInfo(spellID))
    end
else
    function api.GetSpellName(spellID)
        if not (C_Spell and C_Spell.GetSpellName) then return nil end
        return C_Spell.GetSpellName(spellID)
    end
end

if GetSpellTexture then
    function api.GetSpellTexture(spellID)
        return GetSpellTexture(spellID)
    end
else
    function api.GetSpellTexture(spellID)
        if not (C_Spell and C_Spell.GetSpellTexture) then return nil end
        return (C_Spell.GetSpellTexture(spellID))
    end
end

-- clickable chat link of a spell, nil when the client cannot build one.
-- The link text is in MY language, but its tooltip opens in the reader's
-- own client language - the reason the party ask links its buffs.
-- GetSpellLink exists on Era 1.15 / TBC 2.5; Forever only has C_Spell.
function api.GetSpellLink(spellID)
    if not spellID then return nil end
    local f = GetSpellLink or (C_Spell and C_Spell.GetSpellLink)
    if not f then return nil end
    local ok, link = pcall(f, spellID)
    if not ok or api.IsSecret(link) or type(link) ~= "string" or link == "" then return nil end
    return link
end

------------------------------------------------------------------------
-- spellbook
------------------------------------------------------------------------

-- api.SpellbookNames() -> { [name] = book slot }, { [spellID] = true }.
-- Ranks share a name and are listed low to high on every client (Forever
-- still lists each rank separately), so the surviving slot is always the
-- HIGHEST KNOWN rank - which is what the tooltip must show. The id set
-- holds every rank: it tells a REAL cast of mine from the hidden spells
-- that merely share a buff's name (seal and shield damage procs, see
-- ns.NoteOwnCast in Tracker.lua).
-- api.SetSpellBookTooltip(tooltip, slot) -> true when the tooltip was set.

if GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemName then
    local function Book() return BOOKTYPE_SPELL or "spell" end

    function api.SpellbookNames()
        local names, ids = {}, {}
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, numSlots = GetSpellTabInfo(tab)
            for i = offset + 1, offset + numSlots do
                local name = GetSpellBookItemName(i, Book())
                if name then
                    names[name] = i
                    if GetSpellBookItemInfo then
                        local _, spellID = GetSpellBookItemInfo(i, Book())
                        if spellID then ids[spellID] = true end
                    end
                end
            end
        end
        return names, ids
    end

    function api.SetSpellBookTooltip(tooltip, slot)
        if not tooltip.SetSpellBookItem then return false end
        tooltip:SetSpellBookItem(slot, Book())
        return true
    end
elseif C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
    local function Bank()
        return (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    end
    local function TypeSpell()
        return (Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell) or 1
    end

    function api.SpellbookNames()
        local names, ids = {}, {}
        local bank, typeSpell = Bank(), TypeSpell()
        local function addSlot(i)
            local item = C_SpellBook.GetSpellBookItemInfo(i, bank)
            -- the Retail book also lists FUTURE spells (not learned
            -- yet) and flyouts - only a real, castable spell counts
            -- as known. Passives are never a buff to maintain (Omen
            -- of Clarity became one on Forever).
            if item and item.itemType == typeSpell
                and not item.isPassive and not item.isOffSpec then
                local name = C_SpellBook.GetSpellBookItemName(i, bank) or item.name
                if name then
                    names[name] = i
                    if item.spellID then ids[item.spellID] = true end
                end
            end
        end
        for lineIndex = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local line = C_SpellBook.GetSpellBookSkillLineInfo(lineIndex)
            -- off-spec tabs and hidden lines are a Retail concept; skip
            -- them defensively should Forever ever grow them
            if line and not line.shouldHide and (line.offSpecID or 0) == 0 then
                local offset, count = line.itemIndexOffset or 0, line.numSpellBookItems or 0
                for i = offset + 1, offset + count do addSlot(i) end
            end
        end
        -- Profession spells (Find Minerals, Find Herbs, Smelting, ...) are
        -- NOT in any skill line on the Retail engine: they sit on the
        -- spellbook's Professions page, whose slots GetProfessionInfo hands
        -- out (numSpells/spelloffset per profession). Without this a
        -- Forever character only got the tracking entry through a CLASS
        -- tracking (hunter, paladin) - a warlock miner got none.
        if GetProfessions and GetProfessionInfo then
            local p1, p2, p3, p4, p5, p6 = GetProfessions()
            for _, prof in ipairs({ p1 or false, p2 or false, p3 or false,
                p4 or false, p5 or false, p6 or false }) do
                if prof then
                    local ok, _, _, _, _, numSpells, offset = pcall(GetProfessionInfo, prof)
                    if ok and type(numSpells) == "number" and type(offset) == "number" then
                        for i = offset + 1, offset + numSpells do addSlot(i) end
                    end
                end
            end
        end
        return names, ids
    end

    function api.SetSpellBookTooltip(tooltip, slot)
        if not tooltip.SetSpellBookItem then return false end
        tooltip:SetSpellBookItem(slot, Bank())
        return true
    end
else
    -- unknown client: nothing is "known", the addon stays silent instead
    -- of failing to load
    function api.SpellbookNames() return {}, {} end
    function api.SetSpellBookTooltip() return false end
end

-- api.IsPlayerSpell(spellID) -> does the player know this exact spell ID?
-- Only for single-rank lines (minimap tracking): the name-based book gate
-- stays the rule for ranked buffs. Second gate for tracking because the
-- Retail engine keeps profession spells off the normal book pages (see
-- SpellbookNames). IsPlayerSpell exists on Era, TBC and Forever;
-- C_SpellBook.IsSpellKnown is the fallback. Resolved per call.
function api.IsPlayerSpell(spellID)
    if IsPlayerSpell then return IsPlayerSpell(spellID) and true or false end
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        return C_SpellBook.IsSpellKnown(spellID) and true or false
    end
    return false
end

------------------------------------------------------------------------
-- auras
------------------------------------------------------------------------

-- true while the client hides aura data from addons (Forever: any combat).
-- Always false on Era / TBC, where C_Secrets does not exist.
function api.AurasSecret()
    local secrets = C_Secrets
    if not (secrets and secrets.ShouldAurasBeSecret) then return false end
    return secrets.ShouldAurasBeSecret() and true or false
end

-- a secret value may be stored and passed on, but comparing it, testing it
-- or concatenating it throws - check this BEFORE touching an event payload
function api.IsSecret(value)
    if issecretvalue and issecretvalue(value) then return true end
    if canaccessvalue and not canaccessvalue(value) then return true end
    return false
end
local IsSecret = api.IsSecret

-- a table whose CONTENTS are secret (AuraData of a secret aura) throws on
-- the first index - ask before reading any field of it
local function TableReadable(t)
    if type(t) ~= "table" or IsSecret(t) then return false end
    if issecrettable and issecrettable(t) then return false end
    if canaccesstable and not canaccesstable(t) then return false end
    return true
end

-- api.ScanBuffs(unit) -> list, ids, complete, failed
--   list      the buffs this client lets us read:
--             { name, duration, expirationTime, sourceUnit, spellID,
--               instanceID, timingSecret }
--   ids       set of EVERY buff instance id on the unit right now - also
--             the unreadable ones - or nil where the client cannot say
--             (classic clients, or the ids themselves came back secret)
--   complete  true when list holds every buff on the unit
--   failed    a read THREW (rather than answering secret): the client and
--             its own secrecy flag disagreed - nothing here is reliable
--
-- Forever (live build 1.60.1.71037, API docs of that build): aura secrecy
-- is decided PER AURA, not per client state. In combat most buffs are
-- secret, but spells flagged "never secret" stay readable; out of combat
-- most are readable, but spells flagged "always secret" never are. The
-- old whole-list read (GetBuffDataByIndex in one loop) died on the FIRST
-- secret field - one always-secret buff anywhere on you threw the whole
-- scan away and Unbuffed fell back to a stale snapshot OUT of combat
-- (live report 2026-11-22: Righteous Fury "missing" right after a recast,
-- and silent after it had dropped). So every aura is read on its own and
-- an unreadable one only blanks itself.
--
-- C_UnitAuras.GetUnitAuraInstanceIDs carries no secret tag in the docs
-- (Blizzard's own aura container builds on it): when its ids come back
-- readable mid-fight, a pre-fight buff whose instance id has vanished is
-- GONE - dispelled, cancelled, died - which the frozen snapshot alone
-- could never tell. Tracker.lua's ns.ScanUnitAuras does that merge.
if UnitBuff then
    function api.ScanBuffs(unit)
        local list = {}
        for i = 1, 64 do
            local name, _, _, _, duration, expirationTime, source, _, _, spellID = UnitBuff(unit, i)
            if not name then break end
            list[#list + 1] = {
                name = name, duration = duration, expirationTime = expirationTime,
                sourceUnit = source, spellID = spellID,
            }
        end
        return list, nil, true
    end
else
    -- one AuraData -> record, nil when its identity (name) is secret
    local function ReadAura(aura)
        if not TableReadable(aura) then return nil end
        local name = aura.name
        if IsSecret(name) or type(name) ~= "string" then return nil end
        local rec = { name = name }
        local spellID, instanceID = aura.spellId, aura.auraInstanceID
        if not IsSecret(spellID) then rec.spellID = spellID end
        if not IsSecret(instanceID) then rec.instanceID = instanceID end
        local duration, expirationTime = aura.duration, aura.expirationTime
        if IsSecret(duration) or IsSecret(expirationTime) then
            rec.timingSecret = true -- present, but no timer to read
        else
            rec.duration, rec.expirationTime = duration, expirationTime
        end
        local source = aura.sourceUnit
        if not IsSecret(source) and type(source) == "string" then rec.sourceUnit = source end
        if not rec.sourceUnit then
            -- caster token hidden: the client's own "cast by me" flag still
            -- tells my buffs apart (blessing pool: which one did I give?)
            local fromMe = aura.isFromPlayerOrPlayerPet
            if not IsSecret(fromMe) and fromMe == true then rec.sourceUnit = "player" end
        end
        return rec
    end

    -- instance ids, or nil when the client will not hand them out
    local function InstanceIDs(unit)
        local U = C_UnitAuras
        if not (U and U.GetUnitAuraInstanceIDs) then return nil end
        local ok, raw = pcall(U.GetUnitAuraInstanceIDs, unit, "HELPFUL")
        if not ok or not TableReadable(raw) then return nil end
        local order, set = {}, {}
        for _, id in ipairs(raw) do
            if IsSecret(id) then return nil end
            order[#order + 1], set[id] = id, true
        end
        return order, set
    end

    local function InstanceSecret(unit, id)
        local S = C_Secrets
        if not (S and S.ShouldUnitAuraInstanceBeSecret) then return false end
        local ok, secret = pcall(S.ShouldUnitAuraInstanceBeSecret, unit, id)
        if not ok or IsSecret(secret) then return false end -- just try the read
        return secret and true or false
    end

    function api.ScanBuffs(unit)
        local U = C_UnitAuras
        if not U then return {}, nil, false, true end
        local list, complete, failed = {}, true, false
        local order, ids = InstanceIDs(unit)
        if order and U.GetAuraDataByAuraInstanceID then
            for _, id in ipairs(order) do
                local rec
                if not InstanceSecret(unit, id) then
                    local ok, aura = pcall(U.GetAuraDataByAuraInstanceID, unit, id)
                    if ok then rec = ReadAura(aura) else failed = true end
                end
                if rec then
                    rec.instanceID = rec.instanceID or id
                    list[#list + 1] = rec
                else
                    complete = false
                end
            end
            return list, ids, complete, failed
        end
        -- no usable instance ids: walk the list by index, aura by aura
        if not U.GetBuffDataByIndex then return list, nil, false, true end
        for i = 1, 64 do
            local ok, aura = pcall(U.GetBuffDataByIndex, unit, i)
            if not ok then return list, nil, false, true end -- the rest is unknowable
            if aura == nil then break end
            local rec = ReadAura(aura)
            if rec then list[#list + 1] = rec else complete = false end
        end
        return list, nil, complete, false
    end
end

-- /unbuffed adebug: one line per buff instance, what the client lets us see
function api.DescribeBuffs(unit)
    local list, ids, complete = api.ScanBuffs(unit)
    local out = {}
    for _, r in ipairs(list) do
        out[#out + 1] = string.format("%s (id %s, inst %s, %s)", r.name, tostring(r.spellID),
            tostring(r.instanceID), r.timingSecret and "timer SECRET"
            or ((r.expirationTime or 0) > 0 and string.format("%.0fs left", r.expirationTime - GetTime()) or "no timer"))
    end
    local total = 0
    if ids then for _ in pairs(ids) do total = total + 1 end end
    return out, ids and total or nil, complete
end

------------------------------------------------------------------------
-- range / phase (party members)
------------------------------------------------------------------------

-- api.UnitNearby(unit) -> true when within ~40 yd; FAILS OPEN (true) when
-- the client cannot say. Forever's UnitInRange is tagged SecretReturns: it
-- ALWAYS answers addons with secret values, and comparing one threw on
-- every refresh while grouped (the "Unbuffed error" chat lines, which also
-- aborted the refresh and froze the icons). UnitDistanceSquared carries no
-- secret tag there and is what Blizzard's own raid frames fall back on.
-- Live Forever report 2026-11-26: members far away in the open world still
-- nagged - UnitDistanceSquared gave no usable answer either, and failing
-- open let every member count as near. So several sources are asked in
-- turn and the first DEFINITE answer wins; failing open is the last resort.
local RANGE = 40
local RANGE_SQ = RANGE * RANGE

local function plainNumber(v)
    return not IsSecret(v) and type(v) == "number"
end

-- UnitPosition: y, x, z, instanceID - world yards, same instance only
local function DistanceByPosition(unit)
    if not UnitPosition then return nil end
    local ok1, y1, x1, _, i1 = pcall(UnitPosition, "player")
    local ok2, y2, x2, _, i2 = pcall(UnitPosition, unit)
    if not (ok1 and ok2) then return nil end
    if not (plainNumber(y1) and plainNumber(x1) and plainNumber(y2) and plainNumber(x2)) then return nil end
    if IsSecret(i1) or IsSecret(i2) then return nil end
    if i1 ~= i2 then return math.huge end
    local dy, dx = y1 - y2, x1 - x2
    return math.sqrt(dy * dy + dx * dx)
end

-- party member map pins: each unit's map position -> world yards
local function WorldPosOf(unit)
    local m = C_Map
    if not (m and m.GetBestMapForUnit and m.GetPlayerMapPosition and m.GetWorldPosFromMapPos) then return nil end
    local ok, mapID = pcall(m.GetBestMapForUnit, unit)
    if not ok or not plainNumber(mapID) then return nil end
    local okP, pos = pcall(m.GetPlayerMapPosition, mapID, unit)
    if not okP or pos == nil or IsSecret(pos) then return nil end
    local okW, continent, world = pcall(m.GetWorldPosFromMapPos, mapID, pos)
    if not okW or world == nil or IsSecret(world) or not plainNumber(continent) then return nil end
    local x, y = world.x, world.y
    if not (plainNumber(x) and plainNumber(y)) then return nil end
    return continent, x, y
end

local function DistanceByMap(unit)
    local c1, x1, y1 = WorldPosOf("player")
    if not c1 then return nil end
    local c2, x2, y2 = WorldPosOf(unit)
    if not c2 then return nil end
    if c1 ~= c2 then return math.huge end
    local dx, dy = x1 - x2, y1 - y2
    return math.sqrt(dx * dx + dy * dy)
end

-- api.UnitRange(unit) -> nearby, source, yards (source/yards for adebug)
function api.UnitRange(unit)
    -- out of sight (~100 yd): no aura data either, certainly not near
    if UnitIsVisible then
        local ok, vis = pcall(UnitIsVisible, unit)
        if ok and not IsSecret(vis) and vis == false then
            return false, "not visible"
        end
    end
    if UnitInRange then
        local ok, inRange, checked = pcall(UnitInRange, unit)
        if ok and not (IsSecret(inRange) or IsSecret(checked)) and checked ~= false then
            return inRange and true or false, "UnitInRange"
        end
    end
    if UnitDistanceSquared then
        local ok, distSq, checked = pcall(UnitDistanceSquared, unit)
        if ok and not (IsSecret(distSq) or IsSecret(checked))
            and checked and type(distSq) == "number" then
            return distSq <= RANGE_SQ, "UnitDistanceSquared", math.sqrt(distSq)
        end
    end
    local yd = DistanceByPosition(unit)
    if yd then return yd <= RANGE, "UnitPosition", yd end
    yd = DistanceByMap(unit)
    if yd then return yd <= RANGE, "map position", yd end
    return true, "unknown (fail open)"
end

function api.UnitNearby(unit)
    return (api.UnitRange(unit))
end

-- api.UnitRole(unit) -> "TANK" / "HEALER" / "DAMAGER", nil = none / unknown.
-- Set by the group finder's role pick or the party right-click menu.
function api.UnitRole(unit)
    if not UnitGroupRolesAssigned or IsSecret(unit) then return nil end
    local ok, role = pcall(UnitGroupRolesAssigned, unit)
    if not ok or IsSecret(role) or type(role) ~= "string" or role == "NONE" or role == "" then
        return nil
    end
    return role
end

-- api.SpellInRange(spellID, unit) -> true / false, nil = cannot tell.
-- The action bar's own range check: C_Spell.IsSpellInRange (Forever; also
-- on newer Era builds) by id, else the legacy global by name (1 / 0 / nil;
-- the name covers every rank of a spell I know).
function api.SpellInRange(spellID, unit)
    if not spellID or IsSecret(unit) then return nil end
    local f = C_Spell and C_Spell.IsSpellInRange
    if f then
        local ok, r = pcall(f, spellID, unit)
        if ok and r ~= nil and not IsSecret(r) then return r and true or false end
    end
    if IsSpellInRange then
        local name = api.GetSpellName(spellID)
        if name and not IsSecret(name) then
            local ok, r = pcall(IsSpellInRange, name, unit)
            if ok and r ~= nil and not IsSecret(r) then return r == 1 or r == true end
        end
    end
    return nil
end

-- out of reach for a buff cast: the spell's own range, else the 40 yd
-- unit range; anything unknown counts as in range (no false red)
function api.OutOfCastRange(spellID, unit)
    local r = api.SpellInRange(spellID, unit)
    if r == nil then r = api.UnitRange(unit) end
    return r == false
end

-- same phase = in my instance (party frame swirl icon); fails open
function api.UnitSamePhase(unit)
    if not UnitPhaseReason then return true end
    local reason = UnitPhaseReason(unit)
    if IsSecret(reason) then return true end
    return reason == nil
end

-- uiMap id of a unit, nil when unknown / hidden from addons
local function MapOf(unit)
    local get = C_Map and C_Map.GetBestMapForUnit
    if not get then return nil end
    local ok, id = pcall(get, unit)
    if not ok or IsSecret(id) or type(id) ~= "number" then return nil end
    return id
end

local function MapGroupOf(mapID)
    local get = C_Map and C_Map.GetMapGroupID
    if not get then return nil end
    local ok, g = pcall(get, mapID)
    if not ok or IsSecret(g) or type(g) ~= "number" then return nil end
    return g
end

-- api.UnitInMyInstance(unit) -> false only when the unit is POSITIVELY
-- somewhere else; fails open (true) whenever the client cannot say.
-- UnitPhaseReason alone does NOT cover this: it only reports phasing,
-- sharding, war mode, chromie time and Forever's rule sets - a member still
-- standing outside the dungeon reads as "same phase" (live report
-- 2026-11-22: buffs of members not yet zoned in were shown as missing).
-- The member's map is: party member maps reach the client at any distance
-- (the world map draws their pins from it). Multi-floor dungeons give each
-- floor its own map, which share one map group.
function api.UnitInMyInstance(unit)
    if not api.UnitSamePhase(unit) then return false end
    local theirs = MapOf(unit)
    if not theirs then return true end
    local mine = MapOf("player")
    if mine == theirs then return true end
    -- I have no map (a dungeon without a uiMap) but they do: they are out
    if not mine then return false end
    local g1, g2 = MapGroupOf(mine), MapGroupOf(theirs)
    if g1 and g1 == g2 then return true end
    return false
end

-- a unit's GUID as a plain string, nil when hidden from addons
function api.UnitGUIDSafe(unit)
    if IsSecret(unit) or not UnitGUID then return nil end
    local guid = UnitGUID(unit)
    if IsSecret(guid) or type(guid) ~= "string" then return nil end
    return guid
end

-- a unit's name as a plain string, nil when hidden from addons
function api.UnitNameSafe(unit)
    if IsSecret(unit) or not UnitName then return nil end
    local name, realm = UnitName(unit)
    if IsSecret(name) or type(name) ~= "string" then return nil end
    if IsSecret(realm) or type(realm) ~= "string" then realm = nil end
    return name, realm
end

------------------------------------------------------------------------
-- weapon enchants
------------------------------------------------------------------------

-- api.GetWeaponEnchant("mh" | "oh") -> has, remaining MILLISECONDS.
-- has == nil: this client has no weapon enchant API at all.
--
-- Forever moved the shaman imbues, the rogue poisons and Firestone /
-- Spellstone off the classic temp-enchant spell effect (54) onto a new one
-- (360) that applies an enchant of the new type Enum.ItemEnchantType.Imbue
-- (client DB + Blizzard_BuffFrame, build 1.60.1.69913). The legacy global
-- only reports type Temporary, so a freshly cast Rockbiter read as "no
-- enchant" there (live report 2026-09-20). C_Item.GetWeaponEnchantInfo
-- (slot) lists EVERY enchant of the slot and is what Blizzard's own buff
-- frame reads - so unlike the rest of this file the C_ path wins whenever
-- it exists, although the legacy global is still around.
--
-- Anything but a permanent enchant satisfies the slot, as on Era. Should
-- a slot carry an imbue AND a classic temp enchant (sharpening stone), the
-- imbue's timer is the one our lines are about.
local WEAPON_SLOT = { mh = "MainHand", oh = "OffHand" }

function api.GetWeaponEnchant(slot)
    if C_Item and C_Item.GetWeaponEnchantInfo then
        local slots = Enum and Enum.WeaponSlot
        local types = Enum and Enum.ItemEnchantType
        local slotID = (slots and slots[WEAPON_SLOT[slot]]) or (slot == "oh" and 1 or 0)
        local permanent, imbue = (types and types.Permanent) or 1, (types and types.Imbue) or 3
        local has, exp = false, nil
        for _, e in pairs(C_Item.GetWeaponEnchantInfo(slotID) or {}) do
            if e.hasEnchant and e.enchantType ~= permanent
                and (not has or e.enchantType == imbue) then
                has, exp = true, e.timeLeft
            end
        end
        return has, exp
    end
    if not GetWeaponEnchantInfo then return nil end
    local hasMH, mhExp, _, _, hasOH, ohExp = GetWeaponEnchantInfo()
    if slot == "oh" then return hasOH and true or false, ohExp end
    return hasMH and true or false, mhExp
end

-- /unbuffed debug: the raw per-slot list, to see what the client reports
function api.DescribeWeaponEnchants(slot)
    if not (C_Item and C_Item.GetWeaponEnchantInfo) then return "legacy API" end
    local slots = Enum and Enum.WeaponSlot
    local slotID = (slots and slots[WEAPON_SLOT[slot]]) or (slot == "oh" and 1 or 0)
    local out = {}
    for _, e in pairs(C_Item.GetWeaponEnchantInfo(slotID) or {}) do
        out[#out + 1] = string.format("type=%s has=%s id=%s left=%s", tostring(e.enchantType),
            tostring(e.hasEnchant), tostring(e.enchantID), tostring(e.timeLeft))
    end
    return #out > 0 and table.concat(out, "; ") or "none"
end

------------------------------------------------------------------------
-- major cities
------------------------------------------------------------------------

-- uiMap ids of the capitals (locale-independent). Era + Forever verified
-- in the client DB (UiMap, 1.15.9 / 1.60.1.71037): one map each, no
-- sub-floors. TBC adds Silvermoon, the Exodar and Shattrath (TBC Classic
-- map ids) - ids that never occur on the other clients are inert there.
local CAPITAL_MAPS = {
    [1453] = true, -- Stormwind City
    [1454] = true, -- Orgrimmar
    [1455] = true, -- Ironforge
    [1456] = true, -- Thunder Bluff
    [1457] = true, -- Darnassus
    [1458] = true, -- Undercity
    [1947] = true, -- The Exodar (TBC)
    [1954] = true, -- Silvermoon City (TBC)
    [1955] = true, -- Shattrath City (TBC)
}
api.CAPITAL_MAPS = CAPITAL_MAPS

-- true while the player stands in a capital; no map API -> false (the
-- rule then never hides anything)
function api.InMajorCity()
    if not (C_Map and C_Map.GetBestMapForUnit) then return false end
    local mapID = C_Map.GetBestMapForUnit("player")
    if IsSecret(mapID) then return false end
    return CAPITAL_MAPS[mapID] or false
end

------------------------------------------------------------------------
-- minimap tracking
------------------------------------------------------------------------

-- api.ActiveTracking() -> { ids = {[spellID] = true}, names = {[name] =
-- true} } of the tracking spells running now, or nil when the client has
-- no tracking API. Tracking is NOT an aura on these clients. Era 1.15, TBC
-- 2.5 and Forever all list it through C_Minimap.GetTrackingInfo(i) ->
-- { name, texture, active, type, subType, spellID } (Blizzard's own
-- tracking menu, MinimapTracking_Dropdown.lua / API docs of all three
-- branches); Forever's arguments are only restricted for TAINTED secret
-- values, the returns are plain. Last resort: the old one-tracking
-- GetTrackingTexture(), matched by icon (names stay empty).
function api.ActiveTracking()
    local M = C_Minimap
    if M and M.GetNumTrackingTypes and M.GetTrackingInfo then
        local active = { ids = {}, names = {} }
        for i = 1, M.GetNumTrackingTypes() or 0 do
            local info = M.GetTrackingInfo(i)
            if type(info) == "table" and info.active
                and not IsSecret(info.name) and not IsSecret(info.spellID) then
                if info.spellID then active.ids[info.spellID] = true end
                if info.name then active.names[info.name] = true end
            end
        end
        return active
    end
    if GetTrackingTexture then
        local active = { ids = {}, names = {} }
        local tex = GetTrackingTexture()
        if tex then active.texture = tex end
        return active
    end
    return nil
end

------------------------------------------------------------------------
-- items
------------------------------------------------------------------------

-- equip location token ("INVTYPE_WEAPON", ...) of an item id. The Instant
-- variant reads the local item DB - unlike GetItemInfo it never returns
-- nil for a valid id, so no server-cache retry is needed.
function api.GetItemEquipLoc(itemID)
    local instant = GetItemInfoInstant or (C_Item and C_Item.GetItemInfoInstant)
    if instant then return (select(4, instant(itemID))) end
    local info = GetItemInfo or (C_Item and C_Item.GetItemInfo)
    if info then return (select(9, info(itemID))) end
    return nil
end
