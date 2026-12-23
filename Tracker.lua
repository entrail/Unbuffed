local _, ns = ...

-- Tracker: resolves the class's buff lines against the spellbook, scans the
-- player's auras and computes each tracked entry's state:
--   "ok"       buff active, not close to running out -> no icon
--   "expiring" buff active, remaining <= warn threshold -> icon + countdown
--   "missing"  buff not present -> icon
-- Display.lua renders whatever ns.RefreshTracker() computes.

ns.entries = {}        -- ordered tracked entries for the player's class
ns.entryByKey = {}
ns.foreignEntries = {} -- other classes' buffs castable on me (US-41)
ns.partyClasses = {}   -- class tokens currently in the party
ns.dismissed = {}      -- [entryKey] = true: muted until the group disbands
                       -- (session-only, never saved - "lazy buffer" escape)
ns.inCombat = false
ns.testMode = false      -- preview: own container (own + incoming buffs)
ns.testModeGroup = false -- preview: group bars (dummy members)

------------------------------------------------------------------------
-- config access
------------------------------------------------------------------------

-- "no setup needed": tracking and the group flag default ON (nil = on,
-- explicit false = the user unticked). Bounce defaults on too.
-- where = "any" | "instance" | "range" - see WhereAllows below; "range"
-- is the default (open-world noise gate), nil is treated the same.
-- A line may start its config on another "check when" rule (seals: combat
-- only); everything stays user-editable afterwards.
local function NewCfg(entry)
    return {
        bounce = true, combat = (entry and entry.defaultCombat) or "always",
        where = (entry and entry.defaultWhere) or "range", warn = nil,
    }
end

-- Mutex choices (Dampen/Amplify, the armors) are the one exception to
-- default-on: auto-picking one of two opposite buffs would be wrong, so
-- they need an explicit tick - except the member flagged mutexDefault
-- (the armor everyone starts with), which stays default-on.
function ns.IsTracked(entry, cfg)
    if entry.mutex and not entry.mutexDefault then return cfg.track == true end
    -- optIn lines (Forever's 3 min Fear Ward) are utility casts, not
    -- maintenance buffs: available, but silent until ticked
    if entry.optIn then return cfg.track == true end
    return cfg.track ~= false
end

function ns.GetEntryConfig(key)
    local buffs = ns.ClassDB().buffs
    local cfg = buffs[key]
    if not cfg then
        cfg = NewCfg(ns.entryByKey[key])
        buffs[key] = cfg
    end
    return cfg
end

-- effective warn threshold in seconds (0 = expiry warning disabled)
function ns.WarnThreshold(entry, cfg)
    -- explicit 0 = "no countdown, only tell me once it is gone" (2026-08-19);
    -- nil = automatic default from the duration
    if cfg.warn then return cfg.warn end
    -- a line can carry its own automatic threshold (30 s seals: 5 s)
    if entry.defaultWarn then return entry.defaultWarn end
    local dur = ns.ClassDB().durCache[entry.key] or entry.dur
    return ns.DefaultWarn(dur)
end

------------------------------------------------------------------------
-- spellbook + entry resolution
------------------------------------------------------------------------

-- name -> spellbook slot index. Ranks share a name and are listed low to
-- high, so the surviving slot is always the HIGHEST KNOWN rank - which is
-- what tooltips must show (ns.SetBuffTooltip; the entry identity is the
-- rank-1 id, whose tooltip would claim rank 1 forever). The walk itself is
-- client-specific and lives in Compat.lua.
local function SpellbookNames()
    return ns.api.SpellbookNames()
end

-- every spell / aura / item read goes through the adapter (Compat.lua):
-- the classic globals do not exist on WoW Forever
local function GetSpellName(spellID) return ns.api.GetSpellName(spellID) end
local function GetSpellIcon(spellID) return ns.api.GetSpellTexture(spellID) end

------------------------------------------------------------------------
-- US-54: weapon temp enchants (shaman imbues, rogue poisons)
------------------------------------------------------------------------

-- Weapon lines are not auras: presence and remaining time come from
-- GetWeaponEnchantInfo(), per weapon SLOT. One entry per line per EQUIPPED
-- weapon slot is generated here, keyed "mh:<id>"/"oh:<id>" (the spell id
-- alone cannot key both slots). The per-slot mutex makes the imbues (and
-- poisons) the same either/or choice as Dampen/Amplify: ANY temp enchant
-- on the slot satisfies every member, and the one the user ticks is the
-- preferred one - its icon and its cast on a click.
local WEAPON_SLOTS = {
    { slot = "mh", inv = 16 },
    { slot = "oh", inv = 17 },
}

-- slot 17 can also hold a shield or a held-in-off-hand frill; only an
-- actual weapon takes a temp enchant
local OH_WEAPON_LOC = { INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true }

local function SlotHasWeapon(inv)
    if not GetInventoryItemID then return false end
    local itemID = GetInventoryItemID("player", inv)
    if not itemID then return false end
    if inv == 16 then return true end -- the main-hand slot only fits weapons
    -- the instant lookup reads the local item DB - unlike GetItemInfo it
    -- never returns nil for a valid id, so no server-cache retry is needed
    -- (ns.api picks GetItemInfoInstant or its C_Item twin)
    local equipLoc = ns.api.GetItemEquipLoc(itemID)
    return OH_WEAPON_LOC[equipLoc] or false
end

local function BuildWeaponEntries(data, book, entries, byKey)
    for _, ws in ipairs(WEAPON_SLOTS) do
        if SlotHasWeapon(ws.inv) then
            for _, rawLine in ipairs(data) do
                local line = ns.ResolveLine(rawLine) -- nil: not on this client
                if line and line.weapon then
                    local name = GetSpellName(line.id)
                    -- the usual spellbook gate: shaman imbues and the
                    -- rogues' poison-CRAFTING spells all live in the book,
                    -- so knowing the craft spell = having trained the
                    -- poison (nothing shows before the level-20 quest)
                    if name and book[name] then
                        local entry = {
                            key = ws.slot .. ":" .. line.id, -- per-slot config key
                            weapon = ws.slot, invSlot = ws.inv,
                            item = line.items and true or nil,
                            mutex = line.mutex and (line.mutex .. ":" .. ws.slot) or nil,
                            mutexDefault = line.mutexDefault,
                            names = { [name] = true },
                            idByName = { [name] = line.id },
                            lines = { line },
                            dur = line.dur, others = false,
                            minLvl = line.lvl,
                            known = true,
                            primaryName = name, primaryID = line.id,
                            icon = GetSpellIcon(line.id),
                        }
                        entries[#entries + 1] = entry
                        byKey[entry.key] = entry
                    end
                end
            end
        end
    end
end

-- state of one weapon entry: the enchant API (ns.api.GetWeaponEnchant)
-- returns REMAINING milliseconds (not an end time), no name and the
-- classic clients fire no event on expiry -
-- the 1 s heartbeat below is the poll that catches the countdown.
--
-- Hysteresis (live report 2026-08-19): a Rockbiter icon that showed at the
-- 15 s threshold vanished around 5-7 s and came back at 2-3 s. Nothing in
-- this pipeline is time-varying except the API reading itself, so a
-- momentary bad reading (nil/0 expiration, or a jump above the threshold
-- while the enchant is still there) is the only explanation. Once an
-- entry is EXPIRING it therefore stays expiring, counting down locally
-- from the last good reading, until the enchant is really gone (has =
-- false) or the reading is a plausible RECAST (well above both the
-- threshold and the projection - only a fresh cast makes the remaining
-- time go UP). /unbuffed wdebug logs the raw readings to chat.
local RECAST_MARGIN = 10 -- seconds a reading must exceed the projection by
local weaponHold = {}    -- entry.key -> { t = GetTime(), rem = seconds }

local function WeaponDebug(entry, has, exp, verdict, remaining)
    if not (ns.db and ns.db.weaponDebug) then return end
    print(string.format("Unbuffed wdebug %s: has=%s exp=%s -> %s%s", entry.key,
        tostring(has), tostring(exp), verdict,
        remaining and string.format(" (%.1fs)", remaining) or ""))
end

function ns.EvaluateWeaponEntry(entry, cfg)
    if not SlotHasWeapon(entry.invSlot) then -- swap raced the rebuild
        WeaponDebug(entry, nil, nil, "ok/NO WEAPON IN SLOT")
        return "ok", nil
    end
    -- ns.api, not the global: Forever's imbues are invisible to the legacy
    -- GetWeaponEnchantInfo (see Compat.lua)
    local has, exp = ns.api.GetWeaponEnchant(entry.weapon)
    if has == nil then return "ok", nil end -- no enchant API on this client
    if not has then
        weaponHold[entry.key] = nil
        WeaponDebug(entry, has, exp, "missing")
        return "missing", nil
    end
    local remaining = exp and exp > 0 and (exp / 1000) or nil
    local warn = ns.WarnThreshold(entry, cfg)
    local hold = weaponHold[entry.key]
    if hold then
        local now = GetTime()
        local projected = math.max(0, hold.rem - (now - hold.t))
        -- a recast always resets to the FULL duration; anything short of
        -- half of it (or, without a known duration, the threshold plus a
        -- margin) is a glitch reading, however far it jumped
        local recastFloor = math.max(warn + RECAST_MARGIN, (entry.dur or 0) * 0.5)
        if remaining and remaining > recastFloor and remaining > projected + RECAST_MARGIN then
            weaponHold[entry.key] = nil -- recast: fall through to a fresh verdict
        elseif warn > 0 and remaining and remaining <= warn then
            -- good reading while held: re-anchor the countdown to it
            weaponHold[entry.key] = { t = now, rem = remaining }
            WeaponDebug(entry, has, exp, "expiring", remaining)
            return "expiring", remaining
        else
            -- glitchy reading (nil / 0 / a jump): keep the icon, count locally
            WeaponDebug(entry, has, exp, "expiring/HELD", projected)
            return "expiring", projected
        end
    end
    if warn > 0 and remaining and remaining <= warn then
        weaponHold[entry.key] = { t = GetTime(), rem = remaining }
        WeaponDebug(entry, has, exp, "expiring", remaining)
        return "expiring", remaining
    end
    if ns.db and ns.db.weaponDebug and remaining and remaining <= warn + 10 then
        WeaponDebug(entry, has, exp, "ok", remaining) -- the approach to the threshold
    end
    return "ok", remaining
end

-- Tracking entry: any active tracking of the entry's lines satisfies it
-- (matched by spell id or, for the Forever duplicates with other ids, by
-- the localized name - both from the same client). Remembers the active
-- line, so a missing icon suggests (and a click casts) the one used last.
-- No tracking API on this client -> never nag.
function ns.EvaluateTrackingEntry(entry)
    local active = ns.api.ActiveTracking()
    if not active then return "ok", nil, nil end
    for _, line in ipairs(entry.lines) do
        local name = GetSpellName(line.id)
        if active.ids[line.id] or (name and active.names[name])
            or (active.texture and active.texture == GetSpellIcon(line.id)) then
            ns.ClassDB().lastActive[entry.key] = line.id
            return "ok", nil, line.id
        end
    end
    return "missing", nil, nil
end

-- tests: forget held countdowns (a hold on a swapped weapon is harmless:
-- no enchant clears it, a fresh enchant takes the recast branch)
function ns.ResetWeaponHold() weaponHold = {} end

-- Click-to-apply for the poisons: the carried poisons outrank the rank-1
-- data id (a 60 rogue owns Instant Poison VI, not I), so the macro uses
-- the HIGHEST carried rank of the line - and with none in the bags there
-- is nothing to arm at all. line.items is ordered low -> high rank.
local function BestCarriedRank(items)
    local numSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
    local itemAt = C_Container and C_Container.GetContainerItemID or GetContainerItemID
    if not (numSlots and itemAt) then return nil end
    local rankOf = {}
    for i, id in ipairs(items or {}) do rankOf[id] = i end
    local best, bestRank
    for bag = 0, 4 do
        for s = 1, numSlots(bag) or 0 do
            local id = itemAt(bag, s)
            local r = id and rankOf[id]
            if r and (not bestRank or r > bestRank) then bestRank, best = r, id end
        end
    end
    return best
end

function ns.WeaponUseMacro(entry)
    local line = entry.lines and entry.lines[1]
    local itemID = line and BestCarriedRank(line.items)
    if not itemID then return nil end
    -- "/use item:<id>" needs no (localized, rank-suffixed) item name;
    -- the second /use targets the entry's weapon slot
    return string.format("/use item:%d\n/use %d", itemID, entry.invSlot or 16)
end

-- Build ns.entries from BUFF_LINES[class]: flavor-filtered, grouped, and
-- gated to lines the character knows (by localized name, resolved from the
-- rank-1 spell ID - locale-safe, rank-independent).
function ns.BuildEntries()
    local data = ns.BUFF_LINES[ns.playerClass or ""] or {}
    local book, bookIDs = SpellbookNames()
    ns.bookSlots = book -- rank-correct tooltips, refreshed on SPELLS_CHANGED
    ns.bookSpellIDs = bookIDs or {} -- every castable rank's id (ns.NoteOwnCast)
    local entries, byKey, byGroup = {}, {}, {}

    -- the lines every class can have (tracking, food) come FIRST, so a
    -- shared group's config key is the same for every class
    local all = {}
    for _, line in ipairs(ns.GENERAL_LINES or {}) do all[#all + 1] = line end
    for _, line in ipairs(data) do all[#all + 1] = line end

    for _, rawLine in ipairs(all) do
        -- the line as THIS client knows it (Forever overrides merged in),
        -- nil when it does not exist here (TBC-only, removed on Forever...)
        local line = ns.ResolveLine(rawLine)
        if line and not line.weapon then
            local name = GetSpellName(line.id)
            if name then
                local entry = line.group and byGroup[line.group]
                if not entry then
                    entry = {
                        key = line.id, -- first group member's id = stable config key
                        group = line.group,
                        pool = line.pool,
                        mutex = line.mutex,
                        names = {},
                        idByName = {},
                        lines = {},
                        dur = 0,
                        others = false,
                    }
                    if line.group then byGroup[line.group] = entry end
                    entries[#entries + 1] = entry
                    byKey[entry.key] = entry
                end
                entry.names[name] = true
                entry.idByName[name] = line.id
                entry.lines[#entry.lines + 1] = line
                if line.others then entry.others = true end
                if line.noTargets then
                    entry.noTargets = entry.noTargets or {}
                    for token in pairs(line.noTargets) do entry.noTargets[token] = true end
                end
                if line.talent then entry.talent = true end
                if line.tracking then
                    entry.tracking = true
                    entry.displayName = TRACKING or ns.L["Tracking"]
                end
                if line.consumable then entry.consumable = true end
                if line.tankOnly then entry.tankOnly = line.tankOnly end
                if line.noRoles then
                    entry.noRoles = entry.noRoles or {}
                    for role in pairs(line.noRoles) do entry.noRoles[role] = true end
                end
                if line.defaultWhere then entry.defaultWhere = line.defaultWhere end
                if line.defaultCombat then entry.defaultCombat = line.defaultCombat end
                if line.defaultWarn then entry.defaultWarn = line.defaultWarn end
                if line.mutexDefault then entry.mutexDefault = true end
                if line.upgrade then entry.upgrade = true end
                if line.lvl and (not entry.minLvl or line.lvl < entry.minLvl) then
                    entry.minLvl = line.lvl
                end
                -- food needs no spell: everybody can eat. Tracking (single
                -- rank) also counts by exact id: on Forever the profession
                -- spells are not on the normal book pages
                if book[name] or line.consumable
                    or (line.tracking and ns.api.IsPlayerSpell(line.id)) then
                    entry.known = true
                    -- opt-in only when EVERY known member is (a paladin whose
                    -- only tracking is Sense Undead; Forever's Fear Ward)
                    if line.optIn then entry.knownOptIn = true else entry.knownPlain = true end
                    if not entry.primaryName or line.upgrade then
                        -- first KNOWN member = display identity (data order
                        -- puts the single-target buff first); upgrade lines
                        -- keep overwriting, so the HIGHEST known member wins
                        -- (Frost Armor -> Ice Armor)
                        entry.primaryName = name
                        entry.primaryID = line.id
                        entry.icon = GetSpellIcon(line.id)
                        entry.dur = line.dur
                    end
                end
            end
        end
    end

    -- US-54: weapon temp-enchant entries, one per line per equipped slot
    BuildWeaponEntries(data, book, entries, byKey)

    -- keep only entries the character can actually cast
    local known = {}
    for _, e in ipairs(entries) do
        if e.known then
            e.optIn = (e.knownOptIn and not e.knownPlain) or nil
            known[#known + 1] = e
        end
    end
    ns.entries, ns.entryByKey = known, {}
    for _, e in ipairs(known) do ns.entryByKey[e.key] = e end
    return known
end

-- Other classes' castable-on-others buff lines -> tracked entries on ME.
-- No spellbook gate (we can't know what the mage knows); armed at
-- evaluation time only while the providing class is in the party.
-- On the Era client the opposing faction's class simply doesn't exist in
-- your groups; TBC has Blood Elf paladins / Draenei shamans, so no filter
local function ClassAvailableToMe(class)
    -- ... and WoW Forever added Undead paladins and Dwarf shamans, so both
    -- factions field both classes there as well
    if ns.isTBC or ns.isForever then return true end
    if ns.playerFaction == "Horde" and class == "PALADIN" then return false end
    if ns.playerFaction == "Alliance" and class == "SHAMAN" then return false end
    return true
end

-- Racial lines (line.race): which faction that provider race belongs to.
-- There is no cross-faction grouping, so the other side's racials can
-- simply never reach you - drop them like ClassAvailableToMe drops the
-- opposing faction's class. Covers every race that can be a priest.
local RACE_FACTION = {
    Human = "Alliance", Dwarf = "Alliance", NightElf = "Alliance",
    Scourge = "Horde", Troll = "Horde",
}

-- can this racial line's provider race group with me at all?
local function RaceAvailableToMe(race)
    if not race then return true end
    local faction = RACE_FACTION[race]
    return not faction or faction == ns.playerFaction
end

-- the raceFile token ("Dwarf"/"Scourge"/...) - locale-independent, unlike
-- UnitRace's first return
local function UnitRaceToken(unit)
    if not UnitRace then return nil end
    return select(2, UnitRace(unit))
end

-- One-time (v1.3.0): the armor group split into an either/or mutex choice.
-- A character whose remembered armor now lives in a DIFFERENT entry of the
-- same mutex (a Mage Armor / Fel Armor user) carries that choice over
-- instead of suddenly being nagged about the frost line.
function ns.MigrateArmorSplit()
    local db = ns.ClassDB()
    if db.armorSplit then return end
    db.armorSplit = true
    for _, e in ipairs(ns.entries) do
        if e.mutex then
            local last = db.lastActive[e.key]
            if last and last ~= e.key then
                local stillMine = false
                for _, line in ipairs(e.lines) do
                    if line.id == last then stillMine = true break end
                end
                local target = not stillMine and ns.entryByKey[last]
                if target and target.mutex == e.mutex then
                    ns.GetEntryConfig(target.key).track = true
                    ns.GetEntryConfig(e.key).track = false
                    db.lastActive[target.key] = last
                    db.lastActive[e.key] = nil
                end
            end
        end
    end
end

function ns.BuildForeignEntries()
    local list, byGroup = {}, {}
    for _, class in ipairs(ns.CLASS_ORDER) do
        if class ~= ns.playerClass and ClassAvailableToMe(class) then
            for _, rawLine in ipairs(ns.BUFF_LINES[class] or {}) do
                local line = ns.ResolveLine(rawLine)
                if line and line.others and RaceAvailableToMe(line.race) then
                    local name = GetSpellName(line.id)
                    if name then
                        local gkey = line.group and (class .. ":" .. line.group)
                        local entry = gkey and byGroup[gkey]
                        if not entry then
                            entry = {
                                key = line.id, provider = class, foreign = true,
                                group = line.group, pool = line.pool, mutex = line.mutex,
                                names = {}, idByName = {},
                                lines = {}, dur = line.dur, others = true,
                                primaryName = name, icon = GetSpellIcon(line.id),
                                -- racial provider gate; the race locks are
                                -- Era data - TBC 2.3 opened Fear Ward to
                                -- all priests, so the gate is dropped there
                                race = (not ns.isTBC) and line.race or nil,
                            }
                            if gkey then byGroup[gkey] = entry end
                            list[#list + 1] = entry
                        end
                        entry.names[name] = true
                        entry.idByName[name] = line.id
                        entry.lines[#entry.lines + 1] = line
                        if line.talent then entry.talent = true end
                        if line.tankOnly then entry.tankOnly = line.tankOnly end
                        -- the data defaults of who gets nothing from it
                        -- (class + role) hold for ME as the receiver too
                        if line.noTargets then
                            entry.noTargets = entry.noTargets or {}
                            for token in pairs(line.noTargets) do entry.noTargets[token] = true end
                        end
                        if line.noRoles then
                            entry.noRoles = entry.noRoles or {}
                            for role in pairs(line.noRoles) do entry.noRoles[role] = true end
                        end
                        -- lowest member line level = when the provider can
                        -- first deliver SOMETHING of this entry
                        if line.lvl and (not entry.minLvl or line.lvl < entry.minLvl) then
                            entry.minLvl = line.lvl
                        end
                    end
                end
            end
        end
    end
    ns.foreignEntries = list
    return list
end

function ns.UpdatePartyClasses()
    local t = {}    -- token -> member COUNT (blessing pool needs the number)
    local lvls = {} -- token -> highest member level (buff level gate)
    local races = {} -- token -> { raceFile -> highest member level of that
                     -- race }; racial lines gate on the RIGHT race's level,
                     -- not the class's highest member (a lvl 60 Troll priest
                     -- must not vouch for a lvl 10 Dwarf's Fear Ward)
    for i = 1, 4 do
        local unit = "party" .. i
        if UnitExists(unit) then
            local _, token = UnitClass(unit)
            if token then
                t[token] = (t[token] or 0) + 1
                local lvl = UnitLevel and UnitLevel(unit) or 0
                if lvl and lvl > (lvls[token] or 0) then lvls[token] = lvl end
                local race = UnitRaceToken(unit)
                if race then
                    races[token] = races[token] or {}
                    if (lvl or 0) > (races[token][race] or -1) then
                        races[token][race] = lvl or 0
                    end
                end
            end
        end
    end
    ns.partyClasses = t
    ns.partyClassLevel = lvls
    ns.partyClassRace = races
    if next(t) == nil then
        ns.dismissed = {} -- left the group -> dismissals expire
    end
end

-- can any present member of the providing class plausibly know this buff?
-- (learned spells/talents of others are NOT inspectable - the learn-level
-- floor is the best available proxy)
function ns.ProviderAvailable(entry)
    if not ns.partyClasses[entry.provider] then return false end
    if entry.race then
        -- racial line (Fear Ward): only members of the right race count,
        -- and the level floor must be met by one of THEM
        local lvl = ((ns.partyClassRace or {})[entry.provider] or {})[entry.race]
        if not lvl then return false end
        return not entry.minLvl or lvl >= entry.minLvl
    end
    if entry.minLvl and ((ns.partyClassLevel or {})[entry.provider] or 0) < entry.minLvl then
        return false
    end
    return true
end

-- priority order of a pool's entries: user-promoted keys first (stored per
-- class), then data order for the rest
function ns.PoolOrder(pool)
    local db = ns.ClassDB()
    db.poolPrio = db.poolPrio or {}
    local stored = db.poolPrio[pool] or {}
    local valid, inStored, order = {}, {}, {}
    local function collect(entries)
        for _, e in ipairs(entries) do
            if e.pool == pool then valid[e.key] = true end
        end
    end
    collect(ns.entries)
    collect(ns.foreignEntries)
    for _, k in ipairs(stored) do
        if valid[k] and not inStored[k] then
            inStored[k] = true
            order[#order + 1] = k
        end
    end
    local function append(entries)
        for _, e in ipairs(entries) do
            if e.pool == pool and not inStored[e.key] then order[#order + 1] = e.key end
        end
    end
    append(ns.entries)
    append(ns.foreignEntries)
    return order
end

function ns.PromotePoolEntry(pool, key)
    local db = ns.ClassDB()
    db.poolPrio = db.poolPrio or {}
    local order, new = ns.PoolOrder(pool), { key }
    for _, k in ipairs(order) do
        if k ~= key then new[#new + 1] = k end
    end
    db.poolPrio[pool] = new
end

-- quick master switch over ALL incoming buffs (lazy-group escape hatch)
function ns.ForeignEnabled()
    return ns.ClassDB().foreignEnabled ~= false
end

-- master switch over incoming TALENT buffs - the ones a class member may
-- simply not have picked (undetectable, see ns.ProviderAvailable)
function ns.TalentBuffsEnabled()
    return ns.ClassDB().talentBuffs ~= false
end

-- Track-all that respects mutex pairs: only ONE member of a pair gets
-- checked - an already-tracked member keeps the slot (user's choice),
-- otherwise the FIRST data-order member wins (Dampen before Amplify,
-- which is the one you usually want).
function ns.SetTrackAll(entries, check)
    if not check then
        for _, e in ipairs(entries) do ns.GetEntryConfig(e.key).track = false end
        return
    end
    local mutexOwner = {}
    for _, e in ipairs(entries) do
        if e.mutex and not mutexOwner[e.mutex] and ns.GetEntryConfig(e.key).track == true then
            mutexOwner[e.mutex] = e.key
        end
    end
    for _, e in ipairs(entries) do
        if e.mutex and not mutexOwner[e.mutex] then mutexOwner[e.mutex] = e.key end
    end
    for _, e in ipairs(entries) do
        ns.GetEntryConfig(e.key).track = (not e.mutex) or (mutexOwner[e.mutex] == e.key)
    end
end

------------------------------------------------------------------------
-- rebuff request message (US-23)
------------------------------------------------------------------------

-- {player} target: with several providers of the class, prefer one who has
-- NOT buffed me yet - auras carry their caster unit ("source"), so active
-- buffs are attributed to specific members. For pool entries (blessings)
-- any same-pool buff counts as that paladin having spent their blessing.
-- Unattributable (source nil, out of range) or everyone-buffed -> first.
function ns.ResolveAskUnit(entry)
    if not entry.provider then return nil end
    local units = {}
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists(u) then
            local _, token = UnitClass(u)
            -- racial line: never ask the wrong-race member of the class
            if token == entry.provider
                and (not entry.race or UnitRaceToken(u) == entry.race) then
                units[#units + 1] = u
            end
        end
    end
    if #units <= 1 then return units[1] end

    local relevant = {}
    if entry.pool then
        for _, e in ipairs(ns.foreignEntries) do
            if e.pool == entry.pool and e.provider == entry.provider then
                for name in pairs(e.names) do relevant[name] = true end
            end
        end
    else
        for name in pairs(entry.names) do relevant[name] = true end
    end

    -- the scan attributes each aura to its caster's name; on Forever in
    -- combat this is the frozen pre-fight snapshot (see ns.ScanUnitAuras)
    local buffedNames = {}
    local auras = ns.ScanUnitAuras("player", GetTime()) or {}
    for name in pairs(relevant) do
        local aura = auras[name]
        if aura and aura.sourceName then buffedNames[aura.sourceName] = true end
    end
    for _, u in ipairs(units) do
        local n = ns.api.UnitNameSafe(u)
        if n and not buffedNames[n] then return u end
    end
    return units[1]
end

-- all currently-shown incoming buffs of one provider class, in display
-- order - so ONE click can ask for everything that class owes you. The
-- optional state filter keeps a bundle honest: an expiring click must not
-- claim buffs "missing" that are merely running out, and vice versa.
------------------------------------------------------------------------
-- rank of a linked buff
------------------------------------------------------------------------

-- A spell link always names ONE rank - the tooltip shows that rank's
-- numbers, there is no rank-free link. So the ask links the rank the
-- member we ask can actually put on me: the highest one learnable at
-- THEIR level (BuffRanks.lua, trainer data; whether they trained it is not
-- inspectable), and never one more than 10 levels above mine - higher
-- ranks cannot be cast on a target that low.
local TARGET_RANK_SLACK = 10

local rankFlavor, rankOf -- rankOf[any rank id] = rank-1 id of its chain
local function RankTable()
    local flavor = ns.isForever and "Forever" or (ns.isTBC and "TBC") or "Vanilla"
    local data = ns.BUFF_RANKS and ns.BUFF_RANKS[flavor]
    if not data then return nil end
    if rankFlavor ~= flavor then
        rankFlavor, rankOf = flavor, {}
        for root, chain in pairs(data) do
            for _, r in ipairs(chain) do rankOf[r[1]] = root end
        end
    end
    return data
end

local function PlainLevel(unit)
    if not (unit and UnitLevel) then return nil end
    local lvl = UnitLevel(unit)
    if ns.api.IsSecret(lvl) or type(lvl) ~= "number" or lvl <= 0 then return nil end
    return lvl
end

-- highest rank of spellID's chain within both caps; nil = none fits /
-- not a known chain
local function BestRank(data, spellID, casterLvl, targetLvl)
    local chain = data[rankOf[spellID] or spellID]
    if not chain then return nil end
    local best
    for _, r in ipairs(chain) do
        local lvl = r[2]
        if (not casterLvl or lvl <= casterLvl)
            and (not targetLvl or lvl <= targetLvl + TARGET_RANK_SLACK) then
            best = r[1]
        end
    end
    return best
end

-- the spell id to LINK for an entry when asking its provider class.
-- spellID = the icon's suggestion (Arcane Brilliance when that was last
-- seen); when that line is out of reach for the asked member, the entry's
-- other lines are tried in data order (a level 40 mage: Arcane Intellect).
function ns.AskLinkSpellID(entry, spellID)
    local data = RankTable()
    if not data then return spellID end
    local casterLvl = PlainLevel(ns.ResolveAskUnit(entry))
        or ((ns.partyClassLevel or {})[entry.provider])
    if casterLvl and casterLvl <= 0 then casterLvl = nil end
    local targetLvl = PlainLevel("player")
    local best = BestRank(data, spellID, casterLvl, targetLvl)
    if best then return best end
    for _, line in ipairs(entry.lines or {}) do
        best = BestRank(data, line.id, casterLvl, targetLvl)
        if best then return best end
    end
    return spellID
end

-- English name of a buff for the party ask. spellID may be any rank: ranks
-- share their name, so the entry's line with the same (client) name is the
-- one meant - Arcane Brilliance stays apart from Arcane Intellect.
function ns.AskBuffName(entry, spellID)
    local en = ns.ENGLISH_BUFF_NAMES
    if en[spellID] then return en[spellID] end
    local name = GetSpellName(spellID)
    for _, line in ipairs(entry.lines or {}) do
        if en[line.id] and name and GetSpellName(line.id) == name then return en[line.id] end
    end
    return en[entry.key] or name or entry.primaryName
end

-- -> names (plain, English), links (spell link per name; the plain name
-- where the client gives no link) - same length, same order
function ns.CollectMissingForProvider(provider, now, state)
    local names, links = {}, {}
    for _, v in ipairs(ns.ComputeVisible(now or GetTime())) do
        if v.foreign and v.entry.provider == provider
            and (not state or v.state == state) then
            local name = ns.AskBuffName(v.entry, v.spellID)
            names[#names + 1] = name
            links[#links + 1] = ns.api.GetSpellLink(ns.AskLinkSpellID(v.entry, v.spellID)) or name
        end
    end
    return names, links
end

-- chat-friendly time for the {time} tag ("2m 30s"), English like the
-- rest of the ask
local function AskTime(sec)
    sec = math.max(0, math.floor((sec or 0) + 0.5))
    local m, s = math.floor(sec / 60), sec % 60
    if m > 0 and s > 0 then
        return string.format("%dm %ds", m, s)
    elseif m > 0 then
        return string.format("%dm", m)
    end
    return string.format("%ds", s)
end

-- state "expiring" picks the still-up template; remaining (seconds, from
-- the clicked icon) feeds {time}. Both nil = the classic missing message.
function ns.BuildAskMessage(entry, buffName, state, remaining)
    local expiring = state == "expiring"
    local template = ns.db and (expiring and ns.db.askMessageExpiring or ns.db.askMessage)
    if not template or template == "" then
        template = expiring and ns.DEFAULT_ASK_EXPIRING or ns.DEFAULT_ASK
    end
    local cname = ns.ENGLISH_CLASS_NAMES[entry.provider] or entry.provider or ""
    local buffRepl = buffName:gsub("%%", "%%%%") -- literal in a gsub replacement
    local msg = template:gsub("{buff}", buffRepl):gsub("{spell}", buffRepl):gsub("{class}", cname)
    if msg:find("{time}", 1, true) then
        if expiring and remaining then
            msg = msg:gsub("{time}", AskTime(remaining))
        else -- tag in a template with no countdown to report: drop it
            msg = msg:gsub("%s*{time}", ""):gsub("^%s+", "")
        end
    end
    if msg:find("{player}", 1, true) then
        local unit = ns.ResolveAskUnit(entry)
        local pname = unit and ns.api.UnitNameSafe(unit) or cname
        msg = msg:gsub("{player}", pname)
    end
    return msg
end

-- the party ask as sent: {buff} becomes clickable spell links (the reader
-- gets the tooltip in their own client language - plain chat text cannot
-- be translated on the receiving end). A chat line holds 255 bytes and a
-- link costs ~30 extra, so a bundle too long for links falls back to the
-- plain names rather than being cut off mid-link.
local CHAT_MAX = 255
function ns.BuildAskText(entry, names, links, state, remaining)
    if links and #links == #names and #links > 0 then
        local msg = ns.BuildAskMessage(entry, table.concat(links, ", "), state, remaining)
        if #msg <= CHAT_MAX then return msg end
    end
    return ns.BuildAskMessage(entry, table.concat(names, ", "), state, remaining)
end

------------------------------------------------------------------------
-- aura scan + evaluation
------------------------------------------------------------------------

-- WoW Forever hides aura data from addons - mostly for the whole of every
-- fight (verified in-game 2026-09-18), but decided PER AURA (see
-- api.ScanBuffs): in combat most buffs are secret, a few never are; out of
-- combat a few are ALWAYS secret. An unreadable buff is NOT a missing one,
-- and evaluating it as such would light up every icon on every pull.
--
-- So the last known state of each unit is kept (auraCache) and merged with
-- whatever the current scan can read:
--   * a readable buff is the truth, always;
--   * a remembered buff whose aura INSTANCE is still on the unit stays,
--     timed by its absolute expiry (countdowns and "ran out" need no read);
--   * a remembered buff whose instance has VANISHED is gone - dispelled,
--     cancelled, died. This needs readable instance ids (the client hands
--     them out mid-fight on the live build); without them the snapshot is
--     served frozen as before and an early end only shows after the fight;
--   * the same instance replaced by a NEW unreadable one in the same scan
--     is most likely a rebuff by somebody else (new caster = new instance):
--     kept, unpinned, until its old expiry or the end of the fight.
-- Unreadable buffs are ignored out of combat (always-secret auras are
-- never class buffs) and kept from the snapshot in combat.
-- ns.NoteOwnCast below covers my own recasts.
-- Era / TBC read everything live: complete scans, no merge.
local auraCache = {} -- unit -> { [name] = { duration, expires, sourceName, instanceID } }
local lastIDs = {}   -- unit -> instance-id set of the previous scan
local cacheOwner = {} -- unit -> GUID the two above describe (party tokens get re-dealt)

-- longest remaining wins on duplicates (two Thorns, a GotW over a MotW)
local function Put(auras, name, aura)
    local prev = auras[name]
    if not prev or (aura.expires or math.huge) > (prev.expires or math.huge) then
        auras[name] = aura
    end
end

-- the remembered aura of this name / instance, for a timer the client hides
local function FindCached(cached, name, instanceID)
    if not cached then return nil end
    if instanceID then
        for _, a in pairs(cached) do
            if a.instanceID == instanceID then return a end
        end
    end
    return cached[name]
end

-- remaining time recomputed from the absolute expiry; ran-out ones dropped
local function Serve(state, now)
    local auras = {}
    for name, aura in pairs(state) do
        if not aura.expires then
            auras[name] = aura -- no timer (aspects, auras)
        elseif aura.expires > now then
            auras[name] = {
                remaining = aura.expires - now, duration = aura.duration,
                expires = aura.expires, sourceName = aura.sourceName,
                instanceID = aura.instanceID,
            }
        end -- else: it ran out on its own, which needs no read to know
    end
    return auras
end

-- Returns auras, frozen. auras = name -> { remaining, duration, expires,
-- sourceName }; remaining time on OTHER units is only known for auras the
-- player cast (client limitation, accepted in US-40). auras is nil when the
-- data is secret and the unit was never readable (login or /reload
-- mid-fight, a member who joined or came into range mid-fight): "unknown" -
-- callers must not read that as "unbuffed". frozen = some of it is
-- remembered rather than read (the tooltip hint).
function ns.ScanUnitAuras(unit, now)
    local ok, list, ids, complete, failed = pcall(ns.api.ScanBuffs, unit)
    if not ok then
        -- only a client that can turn secret may fail here; anywhere else
        -- it is a real bug and must surface
        if not ns.isForever then error(list, 0) end
        list, ids, complete, failed = {}, nil, false, true
    end
    -- the snapshot belongs to a PERSON, not to a unit token: when "party2"
    -- now means somebody else, what we remembered is about the wrong player
    local guid = ns.api.UnitGUIDSafe(unit)
    if guid and cacheOwner[unit] and cacheOwner[unit] ~= guid then
        auraCache[unit], lastIDs[unit] = nil, nil
    end
    if guid then cacheOwner[unit] = guid end
    local cached = auraCache[unit]
    -- a read that THREW means the client's own flag lags behind (it can
    -- for a frame around a pull): trust the snapshot, as in combat
    local frozenMode = ns.api.AurasSecret() or failed

    local fresh = {}
    for _, rec in ipairs(list) do
        local expires = rec.expirationTime
        if not (expires and expires > 0) then expires = nil end
        local aura = {
            duration = rec.duration, expires = expires, instanceID = rec.instanceID,
            sourceName = rec.sourceUnit and ns.api.UnitNameSafe(rec.sourceUnit) or nil,
        }
        if rec.timingSecret then
            local old = FindCached(cached, rec.name, rec.instanceID)
            if old then aura.duration, aura.expires = old.duration, old.expires end
        end
        if not aura.sourceName and rec.instanceID and cached then
            -- caster hidden now, known before for this very instance
            -- (Forever mid-fight): who cast a running buff cannot change
            local old = cached[rec.name]
            if old and old.instanceID == rec.instanceID then aura.sourceName = old.sourceName end
        end
        Put(fresh, rec.name, aura)
    end
    local prevIDs = lastIDs[unit]
    lastIDs[unit] = ids

    if complete or not frozenMode then
        -- everything readable - or out of combat, where an unreadable
        -- buff is an always-secret one and never ours: the scan is truth
        auraCache[unit] = fresh
        return Serve(fresh, now), false
    end
    if not cached then return nil, true end -- never seen this unit readable

    -- new instances nobody can read: a rebuff may hide behind one
    local newUnknown = false
    if ids and prevIDs then
        local readable = {}
        for _, a in pairs(fresh) do
            if a.instanceID then readable[a.instanceID] = true end
        end
        for id in pairs(ids) do
            if not prevIDs[id] and not readable[id] then newUnknown = true break end
        end
    end

    local state = fresh
    for name, a in pairs(cached) do
        if not state[name] then
            if not (ids and a.instanceID) then
                state[name] = a -- no way to tell: frozen
            elseif ids[a.instanceID] then
                state[name] = a -- still on the unit, just unreadable
            elseif newUnknown then
                -- replaced in the same scan: keep it, no longer pinned
                state[name] = { duration = a.duration, expires = a.expires, sourceName = a.sourceName }
            end -- else: the instance is gone, so is the buff
        end
    end
    auraCache[unit] = state
    return Serve(state, now), true
end

-- A roster change may re-deal the party unit tokens, so a snapshot of
-- "party2" could describe somebody else. Only snapshots whose token now
-- points at a DIFFERENT person (GUID) are dropped: on the modern engine
-- (WoW Forever) GROUP_ROSTER_UPDATE fires constantly - zoning, online
-- state, any member update - and wiping every snapshot on each one made
-- all party bars vanish for the rest of the fight (no readable data mid-
-- fight). Without a readable GUID the old wipe-everything rule applies.
function ns.ForgetPartyAuras()
    for unit in pairs(auraCache) do
        if unit ~= "player" then
            local guid = ns.api.UnitGUIDSafe(unit)
            if not guid or guid ~= cacheOwner[unit] then
                auraCache[unit], lastIDs[unit], cacheOwner[unit] = nil, nil, nil
            end
        end
    end
end

-- tests: drop every snapshot
function ns.ResetAuraCache() auraCache, lastIDs, cacheOwner = {}, {}, {} end

-- Forever mid-fight: UNIT_AURA's updateInfo names the instance ids that
-- were REMOVED. When the full id list (GetUnitAuraInstanceIDs) comes back
-- secret, this is the only way to learn that a buff was right-clicked off
-- or dispelled before the fight ends (live 2026-12-14: Kings cancelled in
-- combat never showed up as missing). Every read is guarded - any secret
-- field and the event is simply ignored.
local function SafeField(t, k)
    if type(t) ~= "table" or ns.api.IsSecret(t) then return nil end
    local ok, v = pcall(function() return t[k] end)
    if not ok or ns.api.IsSecret(v) then return nil end
    return v
end

-- /unbuffed cdebug, mid-fight: what the aura event hands out
local function DescribeUpdateInfo(info)
    if info == nil then return "no payload" end
    if ns.api.IsSecret(info) then return "payload SECRET" end
    if type(info) ~= "table" then return "payload " .. type(info) end
    local ok, removed = pcall(function() return info.removedAuraInstanceIDs end)
    if not ok then return "payload unreadable (secret table)" end
    local full = SafeField(info, "isFullUpdate")
    local r
    if removed == nil then r = "none"
    elseif ns.api.IsSecret(removed) then r = "SECRET"
    elseif type(removed) ~= "table" then r = type(removed)
    else
        local parts = {}
        for i = 1, 64 do
            local okI, id = pcall(function() return removed[i] end)
            if not okI then parts[#parts + 1] = "?" break end
            if id == nil then break end
            parts[#parts + 1] = ns.api.IsSecret(id) and "SECRET" or tostring(id)
        end
        r = "{" .. table.concat(parts, ",") .. "}"
    end
    return string.format("fullUpdate=%s removed=%s", tostring(full), r)
end

function ns.NoteAurasRemoved(unit, updateInfo)
    if unit == "player" and ns.db and ns.db.castDebug and ns.inCombat then
        -- only events that remove something (or hide whether they do):
        -- every hit taken fires UNIT_AURA, most of them add nothing to learn
        local d = DescribeUpdateInfo(updateInfo)
        if not d:find("removed=none", 1, true) and d ~= "no payload" then
            ns.DebugLog("aura event player: " .. d)
        end
    end
    local cached = auraCache[unit]
    if not cached then return false end
    local removed = SafeField(updateInfo, "removedAuraInstanceIDs")
    if type(removed) ~= "table" then return false end
    local gone = {}
    for i = 1, 64 do
        local id = SafeField(removed, i)
        if id == nil then break end
        gone[id] = true
    end
    local changed = false
    for name, a in pairs(cached) do
        if a.instanceID and gone[a.instanceID] then
            cached[name] = nil
            changed = true
            if ns.db and ns.db.castDebug and ns.api.AurasSecret() then
                ns.DebugLog(string.format("%s removed from %s (aura event)", name, unit))
            end
        end
    end
    -- the previous id set must forget them too, or the next scan's
    -- "new unknown instance" check would misread the removal
    local prev = lastIDs[unit]
    if prev then for id in pairs(gone) do prev[id] = nil end end
    return changed
end

-- Forever, mid-fight: my own successful casts are the one aura change that
-- can still be known. A self-only buff lands on me by definition; a buff
-- castable on others needs its target named - by one of OUR click targets
-- (ns.pendingClick) or by the client's own "cast sent" event
-- (ns.NoteCastSent); without either it could have gone to anyone. The snapshot entry is rewritten as a fresh cast; members
-- of the same entry replace each other (aspects, paladin auras).
--
-- ONLY spells from my spellbook count, matched by ID: the client reports
-- hidden triggered spells through the same event, and the damage procs of
-- seals and shields carry the buff's exact NAME ("Seal of Righteousness"
-- has 12 such spells, "Lightning Shield" 30). Matching those by name
-- restarted the timer on every melee swing, so a seal never "ran out"
-- (live report 2026-09-19). /unbuffed cdebug traces the decisions.
local CLICK_WINDOW = 3 -- seconds between the click / send and the cast succeeding

-- UNIT_SPELLCAST_SENT names the target of a cast before it lands - the one
-- thing the success event does not carry. With display-only icons (the
-- Forever default) this is how a buff I put on a party member by hand
-- clears that member's icon mid-fight. Guarded: should the client ever
-- hand these out as secret values, the target simply stays unknown.
local lastSent

-- group unit ("player" / "partyN") behind a unit token, false = somebody
-- outside my group, nil = cannot tell (no such unit / hidden GUID)
local function GroupUnitOf(token)
    local guid = ns.api.UnitGUIDSafe(token)
    if not guid then return nil end
    if guid == ns.api.UnitGUIDSafe("player") then return "player" end
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists(u) and ns.api.UnitGUIDSafe(u) == guid then return u end
    end
    return false
end

-- true / false, nil = cannot tell
local function Assistable(token)
    if not (UnitExists and UnitCanAssist) then return nil end
    local exists = UnitExists(token)
    if ns.api.IsSecret(exists) then return nil end
    if not exists then return false end
    local ok = UnitCanAssist("player", token)
    if ns.api.IsSecret(ok) then return nil end
    return ok and true or false
end

-- Where a helpful cast lands when the send event hides its target (Forever
-- marks that name ConditionalSecret - in combat it comes out secret, so
-- rebuffing a castable-on-others buff mid-fight cleared nothing; live
-- report 2026-12-02). Mirrors the client's own choice: a friendly target
-- gets it, no / a hostile target means auto self-cast. A friendly
-- mouseover that points elsewhere might have been a @mouseover macro -
-- ambiguous, so unknown. Returns "player" / "partyN" or nil.
-- second return: why it is unknown (for /unbuffed cdebug)
function ns.ImplicitCastTarget()
    local dest
    local t = Assistable("target")
    if t == nil then return nil, "target unreadable" end
    if t then
        dest = GroupUnitOf("target")
        if not dest then return nil, "friendly target outside my group (or unreadable)" end
    else
        dest = "player"
    end
    local mo = Assistable("mouseover")
    if mo == nil then return nil, "mouseover unreadable" end
    if mo and GroupUnitOf("mouseover") ~= dest then
        return nil, "friendly mouseover differs from " .. dest
    end
    return dest
end

-- what the last send event told (for /unbuffed cdebug)
local sentNote = "no send event seen"

function ns.NoteCastSent(targetName, spellID, now)
    lastSent = nil
    if ns.api.IsSecret(spellID) then
        sentNote = "send event: spell id hidden"
        return
    end
    if ns.api.IsSecret(targetName) or type(targetName) ~= "string" or targetName == "" then
        local unit, why = ns.ImplicitCastTarget()
        if unit then lastSent = { unit = unit, spellID = spellID, t = now } end
        sentNote = string.format("send event %s: target name %s -> implicit %s",
            tostring(spellID), ns.api.IsSecret(targetName) and "hidden" or "empty",
            unit or ("unknown, " .. tostring(why)))
        return
    end
    lastSent = { target = targetName, spellID = spellID, t = now }
    sentNote = string.format("send event %s: target %s", tostring(spellID), targetName)
end

-- unit token ("player" / "partyN") my last sent cast of this spell went to
local function SentTargetUnit(spellID, now)
    local sent = lastSent
    if not (sent and sent.spellID == spellID and (now - sent.t) <= CLICK_WINDOW) then return nil end
    if sent.unit then return sent.unit end
    -- the send event may carry the realm: "Name-Realm" on classic clients,
    -- "Name Realm" (SPACE) on Forever - live cdebug 2026-12-14: a self-cast
    -- of Kings came in as "Mirari Duskstrider" and matched nobody. Character
    -- names hold neither spaces nor hyphens, so the first word is the name.
    local tName, tRealm = sent.target:match("^([^%s%-]+)[%s%-]+(.+)$")
    tName = tName or sent.target
    local function realmKey(r) return (r:gsub("[%s%-']", "")):lower() end
    local myRealm = GetRealmName and GetRealmName()
    if ns.api.IsSecret(myRealm) or type(myRealm) ~= "string" then myRealm = nil end
    local function isUnit(unit)
        local name, realm = ns.api.UnitNameSafe(unit)
        if not name or name ~= tName then return false end
        if not tRealm then return true end
        -- no realm from UnitName = my own realm
        realm = (realm and realm ~= "") and realm or myRealm
        if not realm then return true end
        return realmKey(tRealm) == realmKey(realm)
    end
    if isUnit("player") then return "player" end
    for i = 1, 4 do
        if UnitExists("party" .. i) and isUnit("party" .. i) then return "party" .. i end
    end
    return nil
end

-- /unbuffed cdebug -> the diagnostics log (ns.DebugLog), not the chat.
-- Only casts of buffs Unbuffed knows are logged: procs and attacks fire
-- the same event on every swing and would bury the interesting lines.
local lastDebug
local function CastDebug(spellID, verdict)
    if ns.db and ns.db.castDebug then
        local line = string.format("cast %s (%s): %s", tostring(spellID),
            type(spellID) == "number" and tostring(GetSpellName(spellID)) or "?", verdict)
        if line == lastDebug then return end -- a repeat adds nothing
        lastDebug = line
        ns.DebugLog(line)
    end
end

function ns.NoteOwnCast(spellID, now)
    -- IsSecret FIRST: even comparing a secret value with nil throws
    if ns.api.IsSecret(spellID) or spellID == nil then
        if ns.inCombat then CastDebug("?", "ignored - the client hides the cast's spell id") end
        return
    end
    -- from my spellbook, matched by ID: the client reports hidden triggered
    -- spells (seal procs) through the same event, see CLICK_WINDOW above
    if not (ns.bookSpellIDs and ns.bookSpellIDs[spellID]) then return end
    local name = GetSpellName(spellID)
    if not name then return end
    local entry
    for _, e in ipairs(ns.entries) do
        if not e.weapon and e.names[name] then entry = e break end
    end
    if not entry then return end -- an attack, a heal: not a buff
    if not ns.api.AurasSecret() then
        -- live data will tell; in a fight that is worth knowing
        if ns.inCombat then CastDebug(spellID, "auras readable right now - the live scan decides") end
        return
    end
    local unit = "player"
    local click = ns.pendingClick
    local clicked = click and click.key == entry.key and (now - click.t) <= CLICK_WINDOW
    if clicked then
        unit = click.unit
    elseif entry.others then
        -- castable on anyone: the send event named the target, else unknown
        unit = SentTargetUnit(spellID, now)
        if not unit then
            CastDebug(spellID, "ignored - castable on others and the target is unknown (" .. sentNote .. ")")
            return
        end
    end
    local cached = auraCache[unit]
    if not cached then
        CastDebug(spellID, "ignored - no pre-fight snapshot of " .. unit)
        return
    end
    -- a recast on top of a running buff refreshes the SAME aura instance:
    -- keep its id, so the instance check can still see it vanish later
    local prev = cached[name]
    for member in pairs(entry.names) do cached[member] = nil end
    if entry.pool then
        -- one blessing of mine per target: the new one replaced my old one
        local me = ns.api.UnitNameSafe("player")
        for _, e in ipairs(ns.entries) do
            if e.pool == entry.pool and e ~= entry then
                for member in pairs(e.names) do
                    local a = cached[member]
                    if a and me and a.sourceName == me then cached[member] = nil end
                end
            end
        end
    end
    local dur = ns.ClassDB().durCache[entry.key] or entry.dur or 0
    cached[name] = {
        duration = dur, expires = dur > 0 and (now + dur) or nil,
        sourceName = ns.api.UnitNameSafe("player"), instanceID = prev and prev.instanceID,
    }
    ns.pendingClick = nil
    CastDebug(spellID, string.format("counted as a fresh cast on %s, %s", unit,
        dur > 0 and (dur .. " s") or "no timer"))
    return true
end

local function CombatAllows(cfg)
    if cfg.combat == "combat" then return ns.inCombat end
    if cfg.combat == "nocombat" then return not ns.inCombat end
    return true
end

-- "Check where" rule (cfg.where, nil = "range"):
--   "any"      check everywhere
--   "instance" only while inside an instance
--   "range"    (default) inside instances always; in the open world only while the
--              relevant unit is within ~40 yd - the member unit for group
--              bars, any capable provider member for incoming buffs. Own
--              self-buffs have no range concept and always pass.
--              Inside an instance distance is ignored, but an incoming buff
--              still needs a provider who has actually zoned in: a member
--              still outside (other map, or other phase) cannot buff me.
local function InInstance()
    if not IsInInstance then return false end
    return IsInInstance() and true or false
end

-- fail open: when range cannot be determined, do not suppress the warning
-- (Compat.lua - Forever's UnitInRange only answers with secret values)
local function UnitNearby(unit)
    return ns.api.UnitNearby(unit)
end

-- A grouped member in a different phase is one who is not in my instance
-- (still outside, or in another one) - Blizzard's party frame draws its
-- swirl icon from this same API. Phase state arrives at any distance,
-- unlike aura data or UnitInRange, so it holds across a whole dungeon.
-- Fail open when the client lacks the API.
local function UnitSamePhase(unit)
    return ns.api.UnitSamePhase(unit)
end

-- can this member buff me right now? inside an instance only "has zoned
-- in" matters (distance is irrelevant there by design: phase AND map, see
-- api.UnitInMyInstance), outside it is the 40 yd range on top
local function UnitReachable(unit)
    if InInstance() then return ns.api.UnitInMyInstance(unit) end
    if not UnitSamePhase(unit) then return false end
    return UnitNearby(unit)
end

local function ProviderReachable(entry)
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists(u) then
            local _, token = UnitClass(u)
            -- racial line: only the right-race member counts
            if token == entry.provider and UnitReachable(u)
                and (not entry.race or UnitRaceToken(u) == entry.race) then
                return true
            end
        end
    end
    return false
end

-- "Tanks" rule (cfg.tankOnly, nil = the line's default): while my group
-- has a TANK, a buff like Thorns only matters on tanks - "instance" = only
-- inside instances (open-world questing: everybody tanks their own mobs,
-- and roles there are leftovers), "always" = everywhere, false = off.
-- Without a group, or with nobody flagged tank, the buff is wanted on
-- everybody as before. Only castable-on-others buffs take the rule.
function ns.TankOnly(entry, cfg)
    if not entry.others then return false end
    local v = cfg.tankOnly
    if v == nil then v = entry.tankOnly end
    if v == true then return "always" end -- unreleased 1.10 dev saves
    if v == "instance" or v == "always" then return v end
    return false
end

local function GroupHasTank()
    if ns.api.UnitRole("player") == "TANK" then return true end
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists(u) and ns.api.UnitRole(u) == "TANK" then return true end
    end
    return false
end

-- unit = who would wear the buff ("player" for my own and incoming ones)
function ns.RoleAllows(entry, cfg, unit)
    -- roles that get nothing from it (Might on a healer)
    if entry.noRoles then
        local role = ns.api.UnitRole(unit)
        if role and entry.noRoles[role] then return false end
    end
    local mode = ns.TankOnly(entry, cfg)
    if not mode then return true end
    if mode == "instance" and not InInstance() then return true end
    if not (IsInGroup and IsInGroup()) then return true end
    if not GroupHasTank() then return true end
    return ns.api.UnitRole(unit) == "TANK"
end

local function WhereAllows(cfg, entry, unit)
    -- extra AND rule on top of the where mode (cfg.noCity): quiet while I
    -- stand in a capital - nobody rebuffs at the auction house
    if cfg.noCity and ns.api.InMajorCity() then return false end
    local mode = cfg.where or "range"
    if mode == "any" then return true end
    if mode == "instance" then return InInstance() end
    -- "range"; group-bar members outside my instance never reach this
    -- (no aura data -> no bar), so only the 40 yd gate applies to them
    if unit then return InInstance() or UnitNearby(unit) end
    if entry.foreign then return ProviderReachable(entry) end
    return true
end

-- one entry against the aura snapshot -> state, remaining, activeLineID.
-- passive = true skips the durCache/lastActive writes (used for OTHER
-- units' auras, which must not pollute the player's own memory)
function ns.EvaluateEntry(entry, cfg, auras, passive)
    local best, bestName
    for name in pairs(entry.names) do
        local aura = auras[name]
        if aura and (not best or (aura.remaining or math.huge) > (best.remaining or math.huge)) then
            best, bestName = aura, name
        end
    end
    if not best then return "missing", nil, nil end
    if not passive and best.duration and best.duration > 0 then
        ns.ClassDB().durCache[entry.key] = best.duration -- self-healing durations
    end
    local activeID = entry.idByName[bestName]
    if activeID and not passive then
        -- remembered so a MISSING icon can show the member that dropped
        -- (matters for icon-per-choice groups: aspects, paladin auras)
        ns.ClassDB().lastActive[entry.key] = activeID
    end
    local warn = ns.WarnThreshold(entry, cfg)
    if warn > 0 and best.remaining and best.remaining <= warn then
        return "expiring", best.remaining, activeID
    end
    return "ok", best.remaining, activeID
end

-- full pass: returns the ordered list of icons to show
-- { { entry, cfg, state = "missing"|"expiring", remaining? }, ... }
local function AuraPresent(entry, auras)
    for name in pairs(entry.names) do
        if auras[name] then return true end
    end
    return false
end

local AddVisible -- defined below EvalList

-- did I cast this entry's buff on the unit? Attributed by caster name. My
-- own casts always report the caster "player" while auras are readable, so
-- a buff WITHOUT a caster came from someone no unit token points at - a
-- paladin outside my group. Only while the client hides auras (Forever
-- mid-fight) can a caster be missing on my own buff; there it counts as
-- mine as long as nobody in the group could have cast it.
local function MyAuraPresent(entry, auras)
    local me = ns.api.UnitNameSafe("player")
    local unknownIsOthers = (ns.partyClasses[ns.playerClass] or 0) > 0
        or not ns.api.AurasSecret()
    for name in pairs(entry.names) do
        local aura = auras[name]
        if aura then
            if aura.sourceName then
                if not me or aura.sourceName == me then return true end
            elseif not unknownIsOthers then
                return true
            end
        end
    end
    return false
end

-- Pool entries (paladin blessings): a target holds ONE buff per provider
-- member, so with P providers and A pool buffs of theirs already on the
-- target, only the top (P - A) tracked-but-missing entries BY PRIORITY may
-- show an icon. Expiring pool buffs are unaffected - they are already on.
--   incoming (isForeign): P = paladins in my group, A = ANY pool buff on me
--   my own (me or a party member): P = 1 (me), A = pool buffs *I* cast -
--     whatever blessing I gave, it is the one I chose for that target (no
--     way to know which class wants which), so no nag for my priority 1;
--     another paladin's blessing does not use up mine
-- eligibleFn(entry, cfg): the caller's own icon gate for that target.
local function PoolMissingAllowance(entries, auras, isForeign, eligibleFn)
    local pools, allowed = {}, {}
    for _, entry in ipairs(entries) do
        if entry.pool then
            local p = pools[entry.pool]
            if not p then
                p = {
                    capacity = isForeign and (ns.partyClasses[entry.provider] or 0) or 1,
                    active = 0,
                    byKey = {},
                }
                pools[entry.pool] = p
            end
            p.byKey[entry.key] = entry
            -- a pool buff consumes a provider, tracked or not
            local spent
            if isForeign then spent = AuraPresent(entry, auras) else spent = MyAuraPresent(entry, auras) end
            if spent then p.active = p.active + 1 end
        end
    end
    for pool, p in pairs(pools) do
        local budget = math.max(0, p.capacity - p.active)
        for _, key in ipairs(ns.PoolOrder(pool)) do
            local entry = p.byKey[key]
            if entry and budget > 0 then
                if eligibleFn(entry, ns.GetEntryConfig(key)) and not AuraPresent(entry, auras) then
                    allowed[key] = true
                    budget = budget - 1
                end
            end
        end
    end
    return allowed
end

-- icon gate of my own / incoming entries (the player's bar)
local function PlayerPoolEligible(isForeign)
    return function(entry, cfg)
        local eligible = ns.IsTracked(entry, cfg) and CombatAllows(cfg)
            and WhereAllows(cfg, entry) and ns.RoleAllows(entry, cfg, "player")
        if isForeign then
            eligible = eligible and not ns.dismissed[entry.key]
                and ns.TargetAllowed(entry, cfg, ns.playerClass)
                and ns.ProviderAvailable(entry)
                and (not entry.talent or ns.TalentBuffsEnabled())
        end
        return eligible
    end
end

-- /unbuffed adebug: every tracked buff of mine, with the gate that decides
-- its icon - tells "the tracker hides it" apart from "the display does"
function ns.ExplainOwnEntries(now)
    local out = {}
    local auras = ns.ScanUnitAuras("player", now)
    if not auras then
        out[1] = "own buffs: aura data unknown"
        return out
    end
    local poolAllowed = PoolMissingAllowance(ns.entries, auras, false, PlayerPoolEligible(false))
    for _, entry in ipairs(ns.entries) do
        local cfg = ns.GetEntryConfig(entry.key)
        local verdict
        if not ns.IsTracked(entry, cfg) then
            verdict = nil -- untracked: not worth a line
        elseif not CombatAllows(cfg) then
            verdict = "hidden: combat rule (" .. tostring(cfg.combat) .. ", inCombat=" .. tostring(ns.inCombat) .. ")"
        elseif cfg.noCity and ns.api.InMajorCity() then
            verdict = "hidden: in a major city"
        elseif not WhereAllows(cfg, entry) then
            verdict = "hidden: where rule (" .. tostring(cfg.where) .. ")"
        elseif not ns.RoleAllows(entry, cfg, "player") then
            verdict = "hidden: role rule"
        else
            local state = entry.weapon and ns.EvaluateWeaponEntry(entry, cfg)
                or entry.tracking and ns.EvaluateTrackingEntry(entry)
                or ns.EvaluateEntry(entry, cfg, auras, true)
            if state == "missing" and entry.pool and not poolAllowed[entry.key] then
                verdict = "hidden: blessing pool (one of mine is on me)"
            else
                verdict = state
            end
        end
        if verdict then out[#out + 1] = string.format("own: %s - %s", entry.primaryName or tostring(entry.key), verdict) end
    end
    return out
end

-- weaponOnly: the aura data is unknown (Forever, secret, never scanned) -
-- only weapon temp enchants, which stay readable in combat, are evaluated
local function EvalList(visible, entries, auras, isForeign, weaponOnly)
    local poolAllowed = PoolMissingAllowance(entries, auras, isForeign, PlayerPoolEligible(isForeign))
    local seenMutex = {}
    for _, entry in ipairs(entries) do
        local cfg = ns.GetEntryConfig(entry.key)
        local eligible = ns.IsTracked(entry, cfg) and CombatAllows(cfg)
            and WhereAllows(cfg, entry) and ns.RoleAllows(entry, cfg, "player")
            and (entry.weapon or entry.tracking or not weaponOnly)
        if isForeign then
            -- armed only while someone of the providing class is in the
            -- party AND high enough level to plausibly know the buff
            eligible = eligible and ns.ProviderAvailable(entry)
                and ns.TargetAllowed(entry, cfg, ns.playerClass)
                and not ns.dismissed[entry.key]
                and (not entry.talent or ns.TalentBuffsEnabled())
        end
        if eligible and entry.mutex then
            -- exclusive pair (Dampen/Amplify): first tracked one wins
            if seenMutex[entry.mutex] then eligible = false else seenMutex[entry.mutex] = true end
        end
        if eligible then
            local state, remaining, activeID
            if entry.weapon then
                -- temp enchants live on the weapon, not in the aura list
                state, remaining = ns.EvaluateWeaponEntry(entry, cfg)
            elseif entry.tracking then
                -- minimap tracking, not an aura (readable in combat too)
                state, remaining, activeID = ns.EvaluateTrackingEntry(entry)
            else
                state, remaining, activeID = ns.EvaluateEntry(entry, cfg, auras)
            end
            if state == "missing" and entry.pool and not poolAllowed[entry.key] then
                state = "ok" -- pool budget exhausted -> suppressed
            end
            if state ~= "ok" then
                AddVisible(visible, entry, cfg, state, remaining, activeID)
            end
        end
    end
end

-- The member a MISSING icon suggests (and the click target casts): what was
-- last seen active, falling back to the primary line. Upgrade entries ignore
-- the memory - a stale "Frost Armor" from leveling must not outlive the Ice
-- Armor you trained at 30; the highest known member is always the answer.
-- Shared with the click-target arming in Display.lua.
function ns.SuggestSpellID(entry)
    if entry.upgrade and entry.primaryID then return entry.primaryID end
    return ns.ClassDB().lastActive[entry.key] or entry.primaryID or entry.key
end

AddVisible = function(visible, entry, cfg, state, remaining, activeID)
    -- icon identity: the active member (expiring), else the suggestion
    local spellID = activeID or ns.SuggestSpellID(entry)
    visible[#visible + 1] = {
        entry = entry, cfg = cfg, state = state, remaining = remaining,
        spellID = spellID,
        icon = GetSpellIcon(spellID) or entry.icon,
        foreign = entry.foreign,
    }
end

function ns.ComputeVisible(now)
    local visible = {}
    if ns.testMode then
        local function preview(entry)
            local cfg = ns.GetEntryConfig(entry.key)
            if ns.IsTracked(entry, cfg) then
                local warn = ns.WarnThreshold(entry, cfg)
                if warn > 0 then
                    AddVisible(visible, entry, cfg, "expiring", warn)
                else
                    AddVisible(visible, entry, cfg, "missing")
                end
            end
        end
        for _, entry in ipairs(ns.entries) do preview(entry) end
        if ns.ForeignEnabled() then
            for _, entry in ipairs(ns.foreignEntries) do preview(entry) end
        end
        return visible
    end

    -- frozen = Forever mid-fight: the last readable snapshot, see
    -- ns.ScanUnitAuras; no snapshot at all = nothing aura-based is knowable
    local auras, frozen = ns.ScanUnitAuras("player", now)
    ns.aurasFrozen = frozen or false
    local unknown = auras == nil
    EvalList(visible, ns.entries, auras or {}, false, unknown)
    if ns.ForeignEnabled() and not unknown then
        EvalList(visible, ns.foreignEntries, auras, true)
    end
    return visible
end

-- Which target classes receive this outgoing buff: cfg.classes[token]
-- (true/false) overrides, nil falls back to the data default (noTargets).
-- The same matrix will drive paladin blessing assignments later.
function ns.TargetAllowed(entry, cfg, classToken)
    if not classToken then return true end
    local override = cfg.classes and cfg.classes[classToken]
    if override ~= nil then return override end
    return not (entry.noTargets and entry.noTargets[classToken])
end

-- US-40: my buffs on party members -> per-member icon lists.
-- members[i] = { unit, name, list = {vis...}, dummy? } for live/dummy
-- members; offline and dead members are skipped entirely.
function ns.ComputeGroupVisible(now)
    local members = {}
    if ns.testModeGroup then
        -- four dummy members so the bars can be positioned anywhere
        for i = 1, 4 do
            local list = {}
            for _, entry in ipairs(ns.entries) do
                local cfg = ns.GetEntryConfig(entry.key)
                if ns.IsTracked(entry, cfg) and cfg.group ~= false and entry.others then
                    local warn = ns.WarnThreshold(entry, cfg)
                    list[#list + 1] = {
                        entry = entry, cfg = cfg,
                        state = warn > 0 and "expiring" or "missing",
                        remaining = warn > 0 and warn or nil,
                        spellID = entry.key, icon = entry.icon,
                    }
                end
            end
            members[i] = { unit = "party" .. i, name = string.format(ns.L["Member %d"], i), list = list, dummy = true }
        end
        return members
    end
    -- raid: party bars are off for now (they track only my subgroup via
    -- party1-4 and did not work well in raids) - no members, no bars
    if IsInRaid and IsInRaid() then return members end
    for i = 1, 4 do
        local unit = "party" .. i
        -- UnitIsVisible: aura data only exists for members within visual
        -- range (~100 yd, same map). Beyond it UnitBuff returns NOTHING,
        -- which rendered a fully buffed member as missing-everything -
        -- the open-world default hides that behind the 40 yd range gate,
        -- but INSTANCES skip that gate by design (live fort report
        -- 2026-08-28). No data -> no bar, like offline/dead members.
        -- Forever mid-fight serves the member's frozen pre-fight snapshot;
        -- a member never scanned (joined or came into range during the
        -- fight) has NO data and gets no bar, exactly like a far-away one.
        local auras = UnitExists(unit) and UnitIsConnected(unit) and not UnitIsDeadOrGhost(unit)
            and (not UnitIsVisible or UnitIsVisible(unit))
            and ns.ScanUnitAuras(unit, now)
        if auras then
            local _, mClass = UnitClass(unit)
            local list = {}
            local function memberEligible(entry, cfg)
                return ns.IsTracked(entry, cfg) and cfg.group ~= false and entry.others and CombatAllows(cfg)
                    and WhereAllows(cfg, entry, unit)
                    and ns.RoleAllows(entry, cfg, unit)
                    and ns.TargetAllowed(entry, cfg, mClass)
            end
            -- blessings: one of mine per member - the one I gave satisfies
            -- the bar, else only my top-priority blessing for them shows
            local poolAllowed = PoolMissingAllowance(ns.entries, auras, false, memberEligible)
            for _, entry in ipairs(ns.entries) do
                local cfg = ns.GetEntryConfig(entry.key)
                if memberEligible(entry, cfg) then
                    local state, remaining, activeID = ns.EvaluateEntry(entry, cfg, auras, true)
                    if state == "missing" and entry.pool and not poolAllowed[entry.key] then
                        state = "ok" -- I already blessed this member
                    end
                    if state ~= "ok" then
                        local spellID = activeID or entry.key
                        list[#list + 1] = {
                            entry = entry, cfg = cfg, state = state, remaining = remaining,
                            spellID = spellID, icon = GetSpellIcon(spellID) or entry.icon,
                        }
                    end
                end
            end
            members[i] = { unit = unit, name = ns.api.UnitNameSafe(unit), class = mClass, list = list }
        end
    end
    return members
end

-- Click-to-buff in combat (US-57) rests on secure buttons, and those may
-- only be created, moved and re-armed OUT of combat. So every out-of-combat
-- pass reserves a slot for each entry that could turn into an icon later in
-- the fight - not just the ones showing now - and Display.lua parks an armed
-- click target on each. These lists are that reservation set: eligibility
-- WITHOUT the aura check (which is the part that flips mid-fight).
-- Incoming buffs are reserved too; they carry no spell (asking in party chat
-- is plain insecure code) but must own a slot so a later icon never lands on
-- a target armed for somebody else's buff.
function ns.ReserveEntries()
    local list = {}
    for _, entry in ipairs(ns.entries) do
        if ns.IsTracked(entry, ns.GetEntryConfig(entry.key)) then list[#list + 1] = entry end
    end
    if ns.ForeignEnabled() then
        for _, entry in ipairs(ns.foreignEntries) do
            local cfg = ns.GetEntryConfig(entry.key)
            if ns.IsTracked(entry, cfg) and not ns.dismissed[entry.key]
                and ns.ProviderAvailable(entry)
                and (not entry.talent or ns.TalentBuffsEnabled()) then
                list[#list + 1] = entry
            end
        end
    end
    return list
end

-- same idea for one party member's bar (own castable-on-others buffs only)
function ns.GroupReserveEntries(memberClass)
    local list = {}
    for _, entry in ipairs(ns.entries) do
        local cfg = ns.GetEntryConfig(entry.key)
        if entry.others and ns.IsTracked(entry, cfg) and cfg.group ~= false
            and ns.TargetAllowed(entry, cfg, memberClass) then
            list[#list + 1] = entry
        end
    end
    return list
end

function ns.RefreshTracker()
    if not ns.db or not ns.playerClass then return end
    local now = GetTime()
    ns.UpdateDisplay(ns.ComputeVisible(now))
    if ns.UpdateGroupBars then
        ns.UpdateGroupBars(ns.ComputeGroupVisible(now))
    end
end

------------------------------------------------------------------------
-- events
------------------------------------------------------------------------

ns.OnLogin(function()
    ns.inCombat = InCombatLockdown() and true or false
    ns.BuildEntries()
    ns.MigrateArmorSplit()
    ns.BuildForeignEntries()
    ns.UpdatePartyClasses()
    ns.RefreshTracker()

    -- 1 s heartbeat FIRST: countdown text, warn-threshold crossings, and a
    -- safety net that keeps state fresh even if an event below is missing
    -- on this client (a failed RegisterEvent must never kill the tracker -
    -- exactly that silently disabled all updates on the era client once)
    ns.ticker = C_Timer.NewTicker(1, function() ns.Safecall(ns.RefreshTracker) end)

    local f = CreateFrame("Frame")
    local function OnEvent(_, event, unit, arg2, arg3, arg4)
        if ns.api.IsSecret(unit) then return end -- never touch a secret token
        if event == "UNIT_AURA" then
            if unit == "player" or (type(unit) == "string" and unit:find("^party%d")) then
                -- arg2 = updateInfo on the modern engine (Forever)
                if ns.isForever then ns.NoteAurasRemoved(unit, arg2) end
                ns.RefreshTracker()
            end
        elseif event == "UNIT_SPELLCAST_SENT" then
            -- (unit, targetName, castGUID, spellID) - Forever only, like the
            -- next one: WHO a cast of mine goes to
            if unit == "player" then ns.NoteCastSent(arg2, arg4, GetTime()) end
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            -- (unit, castGUID, spellID) - auras are unreadable mid-fight,
            -- my own casts are not
            if unit == "player" and ns.NoteOwnCast(arg3, GetTime()) then
                ns.RefreshTracker()
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            ns.inCombat = true
            ns.RefreshTracker()
        elseif event == "PLAYER_REGEN_ENABLED" then
            ns.inCombat = false
            ns.RefreshTracker()
        elseif event == "GROUP_ROSTER_UPDATE" then
            ns.ForgetPartyAuras() -- party unit tokens may now mean someone else
            ns.UpdatePartyClasses()
            ns.RefreshTracker()
        elseif event == "UNIT_PHASE" then
            -- a member zoned into (or out of) my instance: incoming buffs
            -- from them become askable or stop being so (WhereAllows)
            if type(unit) == "string" and unit:find("^party%d") then
                ns.RefreshTracker()
            end
        elseif event == "UNIT_INVENTORY_CHANGED" then
            -- fires for bags too; only the player's equipment matters here
            if unit == "player" then
                ns.BuildEntries()
                ns.RefreshTracker()
            end
        else -- SPELLS_CHANGED (also fires when learning a spell),
             -- PLAYER_EQUIPMENT_CHANGED (weapon swap -> per-slot entries)
            ns.BuildEntries()
            ns.RefreshTracker()
        end
    end
    -- an error in an event handler must reach chat once (ns.Safecall), not
    -- the client error counter: Forever stops reporting Lua errors for the
    -- whole session after 100 of them, and UNIT_AURA fires constantly
    f:SetScript("OnEvent", function(...) ns.Safecall(OnEvent, ...) end)

    local function tryRegister(event)
        local ok = pcall(f.RegisterEvent, f, event)
        if not ok then
            ns.failedEvents = ns.failedEvents or {}
            ns.failedEvents[#ns.failedEvents + 1] = event
        end
    end
    -- unfiltered: group bars (US-40) need party1-4 aura changes too;
    -- the handler filters to player + party units
    tryRegister("UNIT_AURA")
    -- NOT registered: LEARNED_SPELL_IN_TAB - gone from the era client
    -- (verified in-game 2026-07-23), and SPELLS_CHANGED covers learning
    tryRegister("SPELLS_CHANGED")
    tryRegister("PLAYER_REGEN_DISABLED")
    tryRegister("PLAYER_REGEN_ENABLED")
    tryRegister("GROUP_ROSTER_UPDATE")
    tryRegister("PLAYER_ROLES_ASSIGNED") -- "Tanks only" rule
    -- US-54: equipment swaps change which weapon-slot entries exist; expiry
    -- itself fires NO event - the heartbeat above is the poll. Guarded like
    -- the rest: RegisterEvent THROWS on events this client has removed.
    tryRegister("PLAYER_EQUIPMENT_CHANGED")
    tryRegister("UNIT_INVENTORY_CHANGED")
    -- a party member entering/leaving my instance (phase change) flips the
    -- incoming-buff gate; the heartbeat would catch it within a second anyway
    tryRegister("UNIT_PHASE")
    -- tracking switched on/off (Find Herbs, Track Beasts, ...)
    tryRegister("MINIMAP_UPDATE_TRACKING")
    -- Forever hides auras for the length of a fight; a successful cast of my
    -- own is the only way to learn that a buff came back (ns.NoteOwnCast).
    -- Era / TBC read auras live, so they skip the (very chatty) event.
    if ns.isForever then
        tryRegister("UNIT_SPELLCAST_SENT")
        tryRegister("UNIT_SPELLCAST_SUCCEEDED")
    end
end)
