local _, ns = ...

-- Tracker: resolves the class's buff lines against the spellbook, scans the
-- player's auras and computes each tracked entry's state:
--   "ok"       buff active, not close to running out -> no icon
--   "expiring" buff active, remaining <= warn threshold -> icon + countdown
--   "missing"  buff not present -> icon
-- Display.lua renders whatever ns.RefreshTracker() computes.

local BOOKTYPE_SPELL = BOOKTYPE_SPELL or "spell"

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
local function NewCfg()
    return { bounce = true, combat = "always", where = "range", warn = nil }
end

-- Mutex choices (Dampen/Amplify, the armors) are the one exception to
-- default-on: auto-picking one of two opposite buffs would be wrong, so
-- they need an explicit tick - except the member flagged mutexDefault
-- (the armor everyone starts with), which stays default-on.
function ns.IsTracked(entry, cfg)
    if entry.mutex and not entry.mutexDefault then return cfg.track == true end
    return cfg.track ~= false
end

function ns.GetEntryConfig(key)
    local buffs = ns.ClassDB().buffs
    local cfg = buffs[key]
    if not cfg then
        cfg = NewCfg()
        buffs[key] = cfg
    end
    return cfg
end

-- effective warn threshold in seconds (0 = expiry warning disabled)
function ns.WarnThreshold(entry, cfg)
    -- explicit 0 = "no countdown, only tell me once it is gone" (2026-08-19);
    -- nil = automatic default from the duration
    if cfg.warn then return cfg.warn end
    local dur = ns.ClassDB().durCache[entry.key] or entry.dur
    return ns.DefaultWarn(dur)
end

------------------------------------------------------------------------
-- spellbook + entry resolution
------------------------------------------------------------------------

-- name -> spellbook slot index. Ranks share a name and are listed low to
-- high, so the surviving slot is always the HIGHEST KNOWN rank - which is
-- what tooltips must show (ns.SetBuffTooltip; the entry identity is the
-- rank-1 id, whose tooltip would claim rank 1 forever).
local function SpellbookNames()
    local names = {}
    for tab = 1, GetNumSpellTabs() do
        local _, _, offset, numSlots = GetSpellTabInfo(tab)
        for i = offset + 1, offset + numSlots do
            local name = GetSpellBookItemName(i, BOOKTYPE_SPELL)
            if name then names[name] = i end
        end
    end
    return names
end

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
    -- GetItemInfoInstant reads the local item DB - unlike GetItemInfo it
    -- never returns nil for a valid id, so no server-cache retry is needed
    local equipLoc
    if GetItemInfoInstant then
        equipLoc = select(4, GetItemInfoInstant(itemID))
    elseif GetItemInfo then
        equipLoc = select(9, GetItemInfo(itemID))
    end
    return OH_WEAPON_LOC[equipLoc] or false
end

local function BuildWeaponEntries(data, book, entries, byKey)
    for _, ws in ipairs(WEAPON_SLOTS) do
        if SlotHasWeapon(ws.inv) then
            for _, line in ipairs(data) do
                if line.weapon and (not line.tbc or ns.isTBC) then
                    local name = GetSpellInfo(line.id)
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
                            icon = GetSpellTexture(line.id),
                        }
                        entries[#entries + 1] = entry
                        byKey[entry.key] = entry
                    end
                end
            end
        end
    end
end

-- state of one weapon entry: GetWeaponEnchantInfo returns REMAINING
-- milliseconds (not an end time), no name and fires no event on expiry -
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
    if not GetWeaponEnchantInfo then return "ok", nil end
    if not SlotHasWeapon(entry.invSlot) then -- swap raced the rebuild
        WeaponDebug(entry, nil, nil, "ok/NO WEAPON IN SLOT")
        return "ok", nil
    end
    local hasMH, mhExp, _, _, hasOH, ohExp = GetWeaponEnchantInfo()
    local has, exp = hasMH, mhExp
    if entry.weapon == "oh" then has, exp = hasOH, ohExp end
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
    local book = SpellbookNames()
    ns.bookSlots = book -- rank-correct tooltips, refreshed on SPELLS_CHANGED
    local entries, byKey, byGroup = {}, {}, {}

    for _, line in ipairs(data) do
        if (not line.tbc or ns.isTBC) and not line.weapon then
            local name = GetSpellInfo(line.id)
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
                if line.mutexDefault then entry.mutexDefault = true end
                if line.upgrade then entry.upgrade = true end
                if line.lvl and (not entry.minLvl or line.lvl < entry.minLvl) then
                    entry.minLvl = line.lvl
                end
                if book[name] then
                    entry.known = true
                    if not entry.primaryName or line.upgrade then
                        -- first KNOWN member = display identity (data order
                        -- puts the single-target buff first); upgrade lines
                        -- keep overwriting, so the HIGHEST known member wins
                        -- (Frost Armor -> Ice Armor)
                        entry.primaryName = name
                        entry.primaryID = line.id
                        entry.icon = GetSpellTexture(line.id)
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
        if e.known then known[#known + 1] = e end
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
    if ns.isTBC then return true end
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
            for _, line in ipairs(ns.BUFF_LINES[class] or {}) do
                if line.others and (not line.tbc or ns.isTBC)
                    and RaceAvailableToMe(line.race) then
                    local name = GetSpellInfo(line.id)
                    if name then
                        local gkey = line.group and (class .. ":" .. line.group)
                        local entry = gkey and byGroup[gkey]
                        if not entry then
                            entry = {
                                key = line.id, provider = class, foreign = true,
                                group = line.group, pool = line.pool, mutex = line.mutex,
                                names = {}, idByName = {},
                                lines = {}, dur = line.dur, others = true,
                                primaryName = name, icon = GetSpellTexture(line.id),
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

    local buffedNames = {}
    for i = 1, 64 do
        local name, _, _, _, _, _, source = UnitBuff("player", i)
        if not name then break end
        if relevant[name] and source then
            local n = UnitName(source)
            if n then buffedNames[n] = true end
        end
    end
    for _, u in ipairs(units) do
        local n = UnitName(u)
        if n and not buffedNames[n] then return u end
    end
    return units[1]
end

-- all currently-shown incoming buffs of one provider class, in display
-- order - so ONE click can ask for everything that class owes you. The
-- optional state filter keeps a bundle honest: an expiring click must not
-- claim buffs "missing" that are merely running out, and vice versa.
function ns.CollectMissingForProvider(provider, now, state)
    local names = {}
    for _, v in ipairs(ns.ComputeVisible(now or GetTime())) do
        if v.foreign and v.entry.provider == provider
            and (not state or v.state == state) then
            names[#names + 1] = GetSpellInfo(v.spellID) or v.entry.primaryName
        end
    end
    return names
end

-- chat-friendly time for the {time} tag ("2m 30s"); units go through L so
-- locales can rename them
local function AskTime(sec)
    sec = math.max(0, math.floor((sec or 0) + 0.5))
    local m, s = math.floor(sec / 60), sec % 60
    if m > 0 and s > 0 then
        return string.format(ns.L["%dm"], m) .. " " .. string.format(ns.L["%ds"], s)
    elseif m > 0 then
        return string.format(ns.L["%dm"], m)
    end
    return string.format(ns.L["%ds"], s)
end

-- state "expiring" picks the still-up template; remaining (seconds, from
-- the clicked icon) feeds {time}. Both nil = the classic missing message.
function ns.BuildAskMessage(entry, buffName, state, remaining)
    local expiring = state == "expiring"
    local template = ns.db and (expiring and ns.db.askMessageExpiring or ns.db.askMessage)
    if not template or template == "" then
        template = expiring and ns.DEFAULT_ASK_EXPIRING or ns.DEFAULT_ASK
    end
    local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[entry.provider])
        or entry.provider or ""
    local msg = template:gsub("{buff}", buffName):gsub("{spell}", buffName):gsub("{class}", cname)
    if msg:find("{time}", 1, true) then
        if expiring and remaining then
            msg = msg:gsub("{time}", AskTime(remaining))
        else -- tag in a template with no countdown to report: drop it
            msg = msg:gsub("%s*{time}", ""):gsub("^%s+", "")
        end
    end
    if msg:find("{player}", 1, true) then
        local unit = ns.ResolveAskUnit(entry)
        local pname = unit and UnitName(unit) or cname
        msg = msg:gsub("{player}", pname)
    end
    return msg
end

------------------------------------------------------------------------
-- aura scan + evaluation
------------------------------------------------------------------------

-- name -> { remaining, duration }; longest remaining wins on duplicates.
-- Works for any friendly unit; remaining time on OTHER units is only known
-- for auras the player cast (client limitation, accepted in US-40)
function ns.ScanUnitAuras(unit, now)
    local auras = {}
    for i = 1, 64 do
        local name, _, _, _, duration, expirationTime = UnitBuff(unit, i)
        if not name then break end
        local remaining
        if expirationTime and expirationTime > 0 then
            remaining = expirationTime - now
        end
        local prev = auras[name]
        if not prev or (remaining or math.huge) > (prev.remaining or math.huge) then
            auras[name] = { remaining = remaining, duration = duration }
        end
    end
    return auras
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
--              still outside is in a different phase and cannot buff me.
local function InInstance()
    if not IsInInstance then return false end
    return IsInInstance() and true or false
end

-- fail open: when range cannot be determined, do not suppress the warning
local function UnitNearby(unit)
    if not UnitInRange then return true end
    local inRange, checked = UnitInRange(unit)
    if checked == false then return true end
    return inRange and true or false
end

-- A grouped member in a different phase is one who is not in my instance
-- (still outside, or in another one) - Blizzard's party frame draws its
-- swirl icon from this same API. Phase state arrives at any distance,
-- unlike aura data or UnitInRange, so it holds across a whole dungeon.
-- Fail open when the client lacks the API.
local function UnitSamePhase(unit)
    if not UnitPhaseReason then return true end
    return UnitPhaseReason(unit) == nil
end

-- can this member buff me right now? inside an instance only the phase
-- matters (distance is irrelevant there by design), outside it is the
-- 40 yd range on top
local function UnitReachable(unit)
    if not UnitSamePhase(unit) then return false end
    return InInstance() or UnitNearby(unit)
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

local function WhereAllows(cfg, entry, unit)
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

-- Pool entries (paladin blessings): a target holds ONE buff per provider
-- member, so with P paladins and A pool buffs already on me, only the top
-- (P - A) tracked-but-missing entries BY PRIORITY may show an icon.
-- Expiring pool buffs are unaffected - they are already on me.
local function PoolMissingAllowance(entries, auras, isForeign)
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
            -- ANY pool buff on me consumes a provider, tracked or not
            if AuraPresent(entry, auras) then p.active = p.active + 1 end
        end
    end
    for pool, p in pairs(pools) do
        local budget = math.max(0, p.capacity - p.active)
        for _, key in ipairs(ns.PoolOrder(pool)) do
            local entry = p.byKey[key]
            if entry and budget > 0 then
                local cfg = ns.GetEntryConfig(key)
                local eligible = ns.IsTracked(entry, cfg) and CombatAllows(cfg)
                    and WhereAllows(cfg, entry)
                if isForeign then
                    eligible = eligible and not ns.dismissed[key]
                        and ns.ProviderAvailable(entry)
                        and (not entry.talent or ns.TalentBuffsEnabled())
                end
                if eligible and not AuraPresent(entry, auras) then
                    allowed[key] = true
                    budget = budget - 1
                end
            end
        end
    end
    return allowed
end

local function EvalList(visible, entries, auras, isForeign)
    local poolAllowed = PoolMissingAllowance(entries, auras, isForeign)
    local seenMutex = {}
    for _, entry in ipairs(entries) do
        local cfg = ns.GetEntryConfig(entry.key)
        local eligible = ns.IsTracked(entry, cfg) and CombatAllows(cfg)
            and WhereAllows(cfg, entry)
        if isForeign then
            -- armed only while someone of the providing class is in the
            -- party AND high enough level to plausibly know the buff
            eligible = eligible and ns.ProviderAvailable(entry)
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
        icon = GetSpellTexture(spellID) or entry.icon,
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

    local auras = ns.ScanUnitAuras("player", now)
    EvalList(visible, ns.entries, auras, false)
    if ns.ForeignEnabled() then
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
    for i = 1, 4 do
        local unit = "party" .. i
        -- UnitIsVisible: aura data only exists for members within visual
        -- range (~100 yd, same map). Beyond it UnitBuff returns NOTHING,
        -- which rendered a fully buffed member as missing-everything -
        -- the open-world default hides that behind the 40 yd range gate,
        -- but INSTANCES skip that gate by design (live fort report
        -- 2026-08-28). No data -> no bar, like offline/dead members.
        if UnitExists(unit) and UnitIsConnected(unit) and not UnitIsDeadOrGhost(unit)
            and (not UnitIsVisible or UnitIsVisible(unit)) then
            local auras = ns.ScanUnitAuras(unit, now)
            local _, mClass = UnitClass(unit)
            local list = {}
            for _, entry in ipairs(ns.entries) do
                local cfg = ns.GetEntryConfig(entry.key)
                if ns.IsTracked(entry, cfg) and cfg.group ~= false and entry.others and CombatAllows(cfg)
                    and WhereAllows(cfg, entry, unit)
                    and ns.TargetAllowed(entry, cfg, mClass) then
                    local state, remaining, activeID = ns.EvaluateEntry(entry, cfg, auras, true)
                    if state ~= "ok" then
                        local spellID = activeID or entry.key
                        list[#list + 1] = {
                            entry = entry, cfg = cfg, state = state, remaining = remaining,
                            spellID = spellID, icon = GetSpellTexture(spellID) or entry.icon,
                        }
                    end
                end
            end
            members[i] = { unit = unit, name = UnitName(unit), class = mClass, list = list }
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
    f:SetScript("OnEvent", function(_, event, unit)
        if event == "UNIT_AURA" then
            if unit == "player" or (type(unit) == "string" and unit:find("^party%d")) then
                ns.RefreshTracker()
            end
        elseif event == "PLAYER_REGEN_DISABLED" then
            ns.inCombat = true
            ns.RefreshTracker()
        elseif event == "PLAYER_REGEN_ENABLED" then
            ns.inCombat = false
            ns.RefreshTracker()
        elseif event == "GROUP_ROSTER_UPDATE" then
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
    end)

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
    -- US-54: equipment swaps change which weapon-slot entries exist; expiry
    -- itself fires NO event - the heartbeat above is the poll. Guarded like
    -- the rest: RegisterEvent THROWS on events this client has removed.
    tryRegister("PLAYER_EQUIPMENT_CHANGED")
    tryRegister("UNIT_INVENTORY_CHANGED")
    -- a party member entering/leaving my instance (phase change) flips the
    -- incoming-buff gate; the heartbeat would catch it within a second anyway
    tryRegister("UNIT_PHASE")
end)
