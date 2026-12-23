-- WoW Forever: the same addon files booted against the Retail-style API
-- (m.UseForeverAPI() - classic globals removed, C_ namespaces, secret auras
-- in combat), plus the Forever data tier of BuffData.lua.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local function resetTracking(b)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    return b
end

local function track(b, key, cfgOverrides)
    local cfg = b.ns.GetEntryConfig(key)
    cfg.track = true
    for k, v in pairs(cfgOverrides or {}) do cfg[k] = v end
    return cfg
end

local DRUID_NAMES = {
    [1126] = "Mark of the Wild", [21849] = "Gift of the Wild", [467] = "Thorns",
    [16864] = "Omen of Clarity", [16689] = "Nature's Grasp",
}

-- Forever druid: knows MotW, Thorns and (as a PASSIVE) Omen of Clarity;
-- Gift of the Wild is listed as a FUTURE spell, i.e. not learned yet
local function foreverDruid(setup)
    return resetTracking(T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "DRUID"
        m.state.spellNames = DRUID_NAMES
        m.state.spellbook = {
            { name = "Mark of the Wild", subName = "Rank 1" },
            { name = "Mark of the Wild", subName = "Rank 2" },
            { name = "Gift of the Wild", itemType = 2 },
            "Thorns",
            { name = "Omen of Clarity", isPassive = true },
        }
        if setup then setup(m) end
    end))
end

local function enterCombat(b)
    b.m.state.combat = true
    b.m.state.aurasSecret = true
    b.m.Fire("PLAYER_REGEN_DISABLED")
end

local function leaveCombat(b)
    b.m.state.combat = false
    b.m.state.aurasSecret = false
    b.m.Fire("PLAYER_REGEN_ENABLED")
end

local function visibleKeys(b)
    local keys = {}
    for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do keys[v.entry.key] = v end
    return keys
end

------------------------------------------------------------------------
-- adapter
------------------------------------------------------------------------

test("forever: boots without the classic globals and detects the flavor", function()
    local b = foreverDruid()
    assertTrue(b.ns.isForever, "flavor detected")
    assertFalse(b.ns.isTBC, "not TBC")
    assertEqual(b.env.GetSpellInfo, nil, "GetSpellInfo is gone on this client")
    assertEqual(b.env.UnitBuff, nil, "UnitBuff is gone on this client")
    assertEqual(b.ns.api.GetSpellName(1126), "Mark of the Wild", "name via C_Spell")
    assertEqual(b.ns.api.GetSpellTexture(467), "tex:467", "icon via C_Spell")
    assertEqual(b.env.GetSpellLink, nil, "GetSpellLink is gone on this client")
    assertEqual(b.ns.api.GetSpellLink(1126), "|cff71d5ff|Hspell:1126:0|h[Mark of the Wild]|h|r",
        "link via C_Spell")
end)

test("era: the adapter keeps using the classic globals", function()
    local b = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = DRUID_NAMES
        m.state.spellbook = { "Mark of the Wild" }
    end)
    assertFalse(b.ns.isForever, "era is not forever")
    assertFalse(b.ns.api.AurasSecret(), "no secret auras without C_Secrets")
    assertEqual(b.ns.api.GetSpellName(1126), "Mark of the Wild", "name via GetSpellInfo")
    assertEqual(b.ns.bookSlots["Mark of the Wild"], 1, "book slot via spell tabs")
end)

test("forever: spellbook counts only learned, castable spells; highest rank slot wins", function()
    local b = foreverDruid()
    assertEqual(b.ns.bookSlots["Mark of the Wild"], 2, "highest rank slot")
    assertEqual(b.ns.bookSlots["Gift of the Wild"], nil, "future spell is NOT known")
    assertEqual(b.ns.bookSlots["Omen of Clarity"], nil, "passive is not a castable buff")
    assertEqual(b.ns.bookSlots["Thorns"], 4, "plain entry")
    local motw = b.ns.entryByKey[1126]
    assertTrue(motw ~= nil, "MotW entry built")
    assertEqual(motw.primaryName, "Mark of the Wild", "single-target line is the identity")
end)

test("forever: tooltip asks for the book slot with the spell bank enum", function()
    local b = foreverDruid()
    local got
    b.m.GameTooltip.SetSpellBookItem = function(_, slot, bank) got = { slot, bank } end
    b.ns.SetBuffTooltip(b.m.UIParent, 1126)
    assertEqual(got and got[1], 2, "slot of the highest rank")
    assertEqual(got and got[2], 0, "Enum.SpellBookSpellBank.Player, not the classic \"spell\" string")
end)

------------------------------------------------------------------------
-- data tier
------------------------------------------------------------------------

test("forever data: Omen of Clarity is a passive there and no longer tracked", function()
    local b = foreverDruid()
    assertEqual(b.ns.entryByKey[16864], nil, "no omen entry on Forever")
    assertEqual(#b.ns.entries, 2, "MotW group + Thorns")
    -- ... while Era keeps it (covered in test_tracker.lua: 3 entries there)
end)

test("forever data: hour-long buffs, era keeps its durations", function()
    local f = foreverDruid()
    assertEqual(f.ns.entryByKey[1126].dur, 3600, "MotW lasts an hour on Forever")
    local e = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = DRUID_NAMES
        m.state.spellbook = { "Mark of the Wild" }
    end)
    assertEqual(e.ns.entryByKey[1126].dur, 1800, "30 min on Era")
    -- the shared raw line is never mutated by the Forever merge
    assertEqual(f.ns.BUFF_LINES.DRUID[1].dur, 1800, "raw line untouched")
end)

local PALADIN_NAMES = {
    [19740] = "Blessing of Might", [25782] = "Greater Blessing of Might",
    [19742] = "Blessing of Wisdom", [25894] = "Greater Blessing of Wisdom",
    [20217] = "Blessing of Kings", [25898] = "Greater Blessing of Kings",
    [1038] = "Blessing of Salvation", [25895] = "Greater Blessing of Salvation",
    [19977] = "Blessing of Light", [25890] = "Greater Blessing of Light",
    [20911] = "Blessing of Sanctuary", [25899] = "Greater Blessing of Sanctuary",
}

local function findForeign(b, key)
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == key then return e end
    end
    return nil
end

test("forever data: Horde gets paladin buffs, Kings is baseline, Sanctuary is gone", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "WARRIOR"
        m.state.faction = "Horde" -- Undead paladins exist on Forever
        m.state.spellNames = PALADIN_NAMES
    end)
    local kings = findForeign(b, 20217)
    assertTrue(kings ~= nil, "Horde warrior is offered Kings")
    assertFalse(kings.talent, "Kings is baseline on Forever")
    assertEqual(kings.dur, 3600, "blessings last an hour")
    assertEqual(findForeign(b, 20911), nil, "Blessing of Sanctuary does not exist")

    local era = T.boot(function(m)
        m.state.class = "WARRIOR"
        m.state.faction = "Horde"
        m.state.spellNames = PALADIN_NAMES
    end)
    assertEqual(findForeign(era, 20217), nil, "no paladins for the Era Horde")
end)

test("forever data: Fear Ward is a 3 min opt-in utility, never owed by others", function()
    local names = { [1243] = "Power Word: Fortitude", [6346] = "Fear Ward" }
    local asWarrior = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "WARRIOR"
        m.state.spellNames = names
    end)
    assertEqual(findForeign(asWarrior, 6346), nil, "nobody is nagged about Fear Ward")
    assertTrue(findForeign(asWarrior, 1243) ~= nil, "Fortitude is still owed")

    -- a Troll priest knows it on Forever (the Dwarf lock is gone) ...
    local priest = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "PRIEST"
        m.state.race = "Troll"
        m.state.spellNames = names
        m.state.spellbook = { "Power Word: Fortitude", "Fear Ward" }
    end)
    local ward = priest.ns.entryByKey[6346]
    assertTrue(ward ~= nil, "priest can track it")
    assertEqual(ward.dur, 180, "3 minutes")
    assertFalse(ward.others, "no party bar for it")
    -- ... but it stays silent until ticked
    assertFalse(priest.ns.IsTracked(ward, priest.ns.GetEntryConfig(6346)), "opt-in")
    assertEqual(visibleKeys(priest)[6346], nil, "no icon by default")
    track(priest, 6346)
    assertTrue(visibleKeys(priest)[6346] ~= nil, "icon once ticked")
end)

test("forever data: Water Shield talent line and hour-long imbues", function()
    local names = {
        [324] = "Lightning Shield", [408510] = "Water Shield", [24398] = "Water Shield (TBC id)",
        [8017] = "Rockbiter Weapon",
    }
    local function shaman(forever)
        return T.boot(function(m)
            if forever then m.UseForeverAPI() end
            m.state.class = "SHAMAN"
            m.state.spellNames = names
            m.state.spellbook = { "Lightning Shield", "Water Shield", "Rockbiter Weapon" }
            m.state.inventory = { [16] = 100 }
            m.state.items = { [100] = { equipLoc = "INVTYPE_WEAPON" } }
        end)
    end
    local f = shaman(true)
    assertTrue(f.ns.entryByKey[324].names["Water Shield"], "shield group knows Water Shield on Forever")
    assertEqual(f.ns.entryByKey["mh:8017"].dur, 3600, "imbues last an hour")
    local e = shaman(false)
    assertFalse(e.ns.entryByKey[324].names["Water Shield"], "not on Era")
    assertEqual(e.ns.entryByKey["mh:8017"].dur, 300, "5 min on Era")
end)

------------------------------------------------------------------------
-- secret auras in combat
------------------------------------------------------------------------

test("forever combat: a buffed character stays clean, nothing throws", function()
    local b = foreverDruid(function(m)
        m.state.buffs = { { name = "Mark of the Wild", duration = 3600, expirationTime = m.state.now + 3000 } }
    end)
    track(b, 1126)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "buffed out of combat")
    enterCombat(b)
    -- the live client now throws on every index read and answers nil by name
    local ok = pcall(b.m.C_UnitAuras.GetBuffDataByIndex, "player", 1)
    assertFalse(ok, "mock sanity: reads throw while secret")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "still clean: nil is NOT missing")
    assertTrue(b.ns.aurasFrozen, "flagged as frozen for the tooltip hint")
    b.m.Fire("UNIT_AURA", "player", b.m.SECRET) -- secret payload must be ignored
    b.m.RunTickers()
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "heartbeat + UNIT_AURA survive")
end)

test("forever combat: countdown and natural expiry keep working from the snapshot", function()
    local b = foreverDruid(function(m)
        m.state.buffs = { { name = "Thorns", duration = 600, expirationTime = m.state.now + 100 } }
    end)
    track(b, 467, { warn = 30 })
    b.ns.ComputeVisible(b.m.state.now) -- last readable scan
    enterCombat(b)
    b.m.state.now = b.m.state.now + 80 -- 20 s left
    local v = visibleKeys(b)[467]
    assertTrue(v ~= nil, "crossed the warn threshold mid-fight")
    assertEqual(v.state, "expiring", "expiring from the frozen expiry time")
    assertEqual(math.floor(v.remaining + 0.5), 20, "remaining computed locally")
    b.m.state.now = b.m.state.now + 30 -- ran out
    assertEqual(visibleKeys(b)[467].state, "missing", "natural expiry needs no read")
end)

test("forever combat: what was missing before the pull stays missing; regen rescans", function()
    local b = foreverDruid()
    track(b, 1126)
    assertEqual(visibleKeys(b)[1126].state, "missing", "unbuffed")
    enterCombat(b)
    assertEqual(visibleKeys(b)[1126].state, "missing", "still shown in combat")
    -- somebody else buffs me mid-fight: invisible until the fight ends
    b.m.state.buffs = { { name = "Mark of the Wild", duration = 3600, expirationTime = b.m.state.now + 3600 } }
    assertTrue(visibleKeys(b)[1126] ~= nil, "cannot know yet")
    leaveCombat(b)
    assertEqual(visibleKeys(b)[1126], nil, "rescan right after combat")
    assertFalse(b.ns.aurasFrozen, "live again")
end)

test("forever combat: no snapshot (reload mid-fight) shows nothing aura-based", function()
    local b = foreverDruid(function(m)
        m.state.combat = true
        m.state.aurasSecret = true
        -- something unreadable is on me: it could be one of mine
        m.state.buffs = { { name = "Some Proc", duration = 10, expirationTime = m.state.now + 10 } }
    end)
    track(b, 1126)
    track(b, 467)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "unknown is not unbuffed")
    leaveCombat(b)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 2, "real state once readable")
end)

test("forever combat: no snapshot, but NO buff instance at all = really unbuffed", function()
    local b = foreverDruid(function(m)
        m.state.combat = true
        m.state.aurasSecret = true
    end)
    track(b, 1126)
    -- the instance-id list is readable mid-fight and empty: nothing can
    -- hide behind it
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "MotW missing, known at once")
end)

-- The flag and the read can disagree for a frame: the read throws while
-- C_Secrets still says readable. ns.ScanUnitAuras serves the snapshot then,
-- on Forever only - Era can never turn secret, so a failing read there is
-- a real bug and must surface.
test("forever: a read that throws while still flagged readable serves the snapshot", function()
    local b = foreverDruid(function(m)
        m.state.buffs = { { name = "Mark of the Wild", duration = 3600, expirationTime = m.state.now + 3000 } }
    end)
    local auras, frozen = b.ns.ScanUnitAuras("player", b.m.state.now)
    assertTrue(auras and auras["Mark of the Wild"] ~= nil, "readable scan")
    assertFalse(frozen, "live")
    b.m.C_UnitAuras.GetAuraDataByAuraInstanceID = function() error("read failed although readable", 2) end
    assertFalse(b.ns.api.AurasSecret(), "the flag still says readable")
    local ok
    ok, auras, frozen = pcall(b.ns.ScanUnitAuras, "player", b.m.state.now)
    assertTrue(ok, "nothing escapes: " .. tostring(auras))
    assertTrue(frozen, "served frozen")
    assertTrue(auras and auras["Mark of the Wild"] ~= nil, "from the snapshot")
end)

test("era: a read that throws surfaces instead of serving the snapshot", function()
    local b = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = DRUID_NAMES
        m.state.spellbook = { "Mark of the Wild" }
        m.state.buffs = { { name = "Mark of the Wild", duration = 1800, expirationTime = m.state.now + 1000 } }
    end)
    local auras = b.ns.ScanUnitAuras("player", b.m.state.now)
    assertTrue(auras and auras["Mark of the Wild"] ~= nil, "readable scan")
    b.m.UnitBuff = function() error("UnitBuff failed", 2) end
    local ok, err = pcall(b.ns.ScanUnitAuras, "player", b.m.state.now)
    assertFalse(ok, "raised")
    assertTrue(tostring(err):find("UnitBuff failed", 1, true), "the read's own error: " .. tostring(err))
end)

test("forever combat: weapon imbues stay live (not secret on the client)", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "SHAMAN"
        m.state.spellNames = { [8017] = "Rockbiter Weapon" }
        m.state.spellbook = { "Rockbiter Weapon" }
        m.state.inventory = { [16] = 100 }
        m.state.items = { [100] = { equipLoc = "INVTYPE_WEAPON" } }
        m.state.weaponEnchants = { mh = { remainingMs = 3000000, enchantType = 3 } }
        m.state.combat = true
        m.state.aurasSecret = true -- even with no aura snapshot at all
    end)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "imbued")
    b.m.state.weaponEnchants = {}
    local v = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#v, 1, "imbue dropped mid-fight: seen at once")
    assertEqual(v[1].entry.key, "mh:8017", "the rockbiter entry")
end)

-- Live report 2026-09-20: Rockbiter / Flametongue stayed "missing" on
-- Forever right after the cast. The imbues are enchant type Imbue there,
-- which the legacy GetWeaponEnchantInfo global does not report.
local function foreverShaman(enchants)
    return T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "SHAMAN"
        m.state.spellNames = { [8017] = "Rockbiter Weapon" }
        m.state.spellbook = { "Rockbiter Weapon" }
        m.state.inventory = { [16] = 100 }
        m.state.items = { [100] = { equipLoc = "INVTYPE_WEAPON" } }
        m.state.weaponEnchants = { mh = enchants }
    end)
end

test("forever: an imbue-type enchant counts although the legacy global misses it", function()
    local b = foreverShaman({ remainingMs = 3500000, enchantType = 3 })
    assertFalse((b.m.GetWeaponEnchantInfo()), "the legacy global is blind to imbues")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "imbued -> quiet")

    -- its real timer drives the warning (60 min imbue -> 3 min warn)
    b.m.state.weaponEnchants.mh = { remainingMs = 100000, enchantType = 3 }
    local v = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(v[1] and v[1].state, "expiring", "100 s left < 180 s warn")
    assertEqual(math.floor(v[1].remaining), 100, "remaining seconds from the imbue")
end)

test("forever: a permanent enchant is no imbue, the imbue timer beats a stone", function()
    local b = foreverShaman({ remainingMs = 0, enchantType = 1 })
    local v = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(v[1] and v[1].state, "missing", "permanent enchant only")

    -- sharpening stone (temporary) next to a nearly expired imbue
    b.m.state.weaponEnchants.mh = {
        { remainingMs = 1700000, enchantType = 2 },
        { remainingMs = 60000, enchantType = 3 },
    }
    v = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(v[1] and v[1].state, "expiring", "the imbue reading wins")
    assertEqual(math.floor(v[1].remaining), 60)

    -- a stone alone still satisfies the slot, as on Era
    b.ns.ResetWeaponHold() -- not a recast of the held, expiring imbue
    b.m.state.weaponEnchants.mh = { remainingMs = 1700000, enchantType = 2 }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "any temp enchant -> quiet")
end)

test("forever combat: my own successful cast refreshes the snapshot", function()
    local b = foreverDruid()
    track(b, 467) -- Thorns is castable on others
    track(b, 16689)
    enterCombat(b)
    assertTrue(visibleKeys(b)[467] ~= nil, "thorns missing")

    -- a manual Thorns cast could have gone to anyone: no change
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 467)
    assertTrue(visibleKeys(b)[467] ~= nil, "target unknown -> still missing")

    -- a click on OUR icon names the target; the cast event confirms it
    -- (the aura lands first - a new instance nobody can read)
    b.ns.NoteClick(467, "player")
    b.m.state.buffs = { { name = "Thorns", duration = 600, expirationTime = b.m.state.now + 600 } }
    b.m.Fire("UNIT_AURA", "player")
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 467)
    assertEqual(visibleKeys(b)[467], nil, "click + success -> buff is back")
    b.m.state.buffs = {} -- (dispelled later on; the fight's end will tell)

    -- a secret spell id is ignored without touching it
    b.ns.NoteClick(467, "player")
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", b.m.SECRET)
    -- a failed click (no success event) changes nothing either
    leaveCombat(b)
    assertTrue(visibleKeys(b)[467] ~= nil, "live data wins after the fight (mock never had the buff)")
end)

test("forever combat: a self-only buff I cast lands on me without a click", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "SHAMAN"
        m.state.spellNames = { [324] = "Lightning Shield" }
        m.state.spellbook = { "Lightning Shield" }
    end)
    enterCombat(b)
    assertTrue(visibleKeys(b)[324] ~= nil, "shield missing")
    b.m.state.buffs = { { name = "Lightning Shield", duration = 600, expirationTime = b.m.state.now + 600 } }
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 324)
    assertEqual(visibleKeys(b)[324], nil, "recast mid-fight clears the icon")
    b.m.state.now = b.m.state.now + 601
    assertTrue(visibleKeys(b)[324] ~= nil, "and it still runs out after its 10 minutes")
end)

test("forever combat: party bars use the member snapshot; unknown members get no bar", function()
    local b = foreverDruid(function(m)
        m.state.party = { "WARRIOR", "MAGE" }
        m.state.unitBuffs = {
            party1 = { { name = "Mark of the Wild", duration = 3600, expirationTime = m.state.now + 3000 } },
        }
    end)
    track(b, 1126, { where = "any" })
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 0, "party1 buffed")
    assertEqual(#members[2].list, 1, "party2 missing MotW")
    enterCombat(b)
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 0, "party1 still buffed from the snapshot")
    assertEqual(#members[2].list, 1, "party2 still missing")

    -- the modern client fires roster updates constantly: same people,
    -- snapshots stay (the bars used to vanish for the rest of the fight)
    b.m.Fire("GROUP_ROSTER_UPDATE")
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 0, "party1 still known after a no-op roster update")
    assertEqual(#members[2].list, 1, "party2 still missing")

    -- a REAL change re-deals the unit tokens: that snapshot is dropped
    b.m.state.partyNames = { "Newcomer", "Party2" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(members[1], nil, "someone else on party1: no data -> no bar, not a false alarm")
    assertEqual(#members[2].list, 1, "party2 unaffected")
    leaveCombat(b)
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[2].list, 1, "bars are back after the fight")
end)

test("forever: party bars are display only, even with a left-over opt-in", function()
    local b = foreverDruid(function(m)
        m.state.party = { "WARRIOR" }
    end)
    b.ns.db.clickable = true -- the old /unbuffed clicks on
    track(b, 1126, { where = "any" })
    b.ns.RefreshTracker()
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "party1 missing MotW: icon shown")
    for _, f in ipairs(b.m.__frames) do
        assertFalse(f.__protected, "but no secure click target behind it")
    end
end)
