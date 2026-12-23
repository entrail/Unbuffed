-- Tracker tests: entry resolution (grouping, flavor, spellbook gate) and
-- the missing/expiring/ok state machine incl. combat filter and durCache.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

-- tracking defaults ON ("no setup needed"); scenario tests start from a
-- clean untracked slate and opt individual buffs back in via track()
local function resetTracking(b)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    return b
end

-- druid boot: knows MotW, GotW, Thorns, Omen of Clarity; NOT Nature's Grasp
local function druidBoot(setup)
    return resetTracking(T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = {
            [1126] = "Mark of the Wild",
            [21849] = "Gift of the Wild",
            [467] = "Thorns",
            [16864] = "Omen of Clarity",
            [16689] = "Nature's Grasp",
        }
        m.state.spellbook = { "Mark of the Wild", "Gift of the Wild", "Thorns", "Omen of Clarity" }
        if setup then setup(m) end
    end))
end

local function track(b, key, cfgOverrides)
    local cfg = b.ns.GetEntryConfig(key)
    cfg.track = true
    for k, v in pairs(cfgOverrides or {}) do cfg[k] = v end
    return cfg
end

test("entries: groups merge, unknown lines drop, order kept", function()
    local b = druidBoot()
    local e = b.ns.entries
    assertEqual(#e, 3, "entry count") -- motw-group, Thorns, OoC (NG unknown)
    assertEqual(e[1].key, 1126, "group key = first member id")
    assertEqual(e[1].primaryName, "Mark of the Wild", "primary = first known")
    assertTrue(e[1].names["Gift of the Wild"], "group carries member names")
    assertEqual(e[2].key, 467, "thorns entry")
    assertEqual(e[3].key, 16864, "omen entry")
end)

test("fresh install tracks everything (no setup needed)", function()
    -- raw boot WITHOUT the test reset: defaults apply
    local b = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = {
            [1126] = "Mark of the Wild", [21849] = "Gift of the Wild",
            [467] = "Thorns", [16864] = "Omen of Clarity",
        }
        m.state.spellbook = { "Mark of the Wild", "Gift of the Wild", "Thorns", "Omen of Clarity" }
    end)
    -- unbuffed character -> all three entries (motw group, thorns, omen)
    -- show missing out of the box
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 3, "everything tracked by default")

    -- mutex pairs are the exception: they need an explicit choice
    local b2 = T.boot(function(m)
        m.state.class = "MAGE"
        m.state.spellNames = { [604] = "Dampen Magic", [1008] = "Amplify Magic" }
        m.state.spellbook = { "Dampen Magic", "Amplify Magic" }
    end)
    assertEqual(#b2.ns.ComputeVisible(b2.m.state.now), 0, "mutex pair stays opt-in")
end)

test("missing buff shows, either group member satisfies", function()
    local b = druidBoot()
    track(b, 1126)
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "missing icon")
    assertEqual(vis[1].state, "missing")

    -- the GROUP buff satisfies the entry (the WA needed custom Lua for this)
    b.m.state.buffs = { { name = "Gift of the Wild", duration = 3600, expirationTime = b.m.state.now + 3000 } }
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 0, "GotW active -> motw entry ok")
end)

test("expiring below threshold, remaining reported", function()
    local b = druidBoot()
    track(b, 1126)
    b.m.state.buffs = { { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 100 } }
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].state, "expiring") -- default warn for 30 min = 180 s
    assertEqual(math.floor(vis[1].remaining), 100, "remaining seconds")
end)

test("per-buff warn override wins over the default", function()
    local b = druidBoot()
    track(b, 467, { warn = 300 })
    b.m.state.buffs = { { name = "Thorns", duration = 600, expirationTime = b.m.state.now + 250 } }
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "expiring", "250 s < override 300")

    b.ns.GetEntryConfig(467).warn = nil
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 0, "250 s > default 30 s for a 10 min buff")
end)

test("warn = 0 means missing-only: no countdown, icon only once the buff is gone", function()
    local b = druidBoot()
    track(b, 467, { warn = 0 })
    assertEqual(b.ns.WarnThreshold(b.ns.entryByKey[467], b.ns.GetEntryConfig(467)), 0,
        "explicit 0 is honoured, not replaced by the default")
    b.m.state.buffs = { { name = "Thorns", duration = 600, expirationTime = b.m.state.now + 2 } }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "2 s left, still quiet")
    b.m.state.buffs = {}
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "missing", "gone -> missing icon")
end)

test("combat filter gates visibility", function()
    local b = druidBoot()
    track(b, 1126, { combat = "combat" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "out of combat -> hidden")
    b.m.Fire("PLAYER_REGEN_DISABLED")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "in combat -> shown")
    b.m.Fire("PLAYER_REGEN_ENABLED")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "combat over -> hidden")

    track(b, 1126, { combat = "nocombat" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "nocombat shows out of combat")
end)

test("where=instance gates visibility to instances", function()
    local b = druidBoot()
    track(b, 1126, { where = "instance" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "open world -> hidden")
    b.m.state.inInstance = true
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "instance -> shown")

    -- own self-buff with "range": no range concept -> always checked
    track(b, 1126, { where = "range" })
    b.m.state.inInstance = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "range rule passes own self-buffs")
end)

test("where=range gates incoming buffs by provider range", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE" }
    end)
    track(b, 1459, { where = "range" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "mage in range -> nag")
    b.m.state.unitRange.party1 = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "mage out of range in open world -> quiet")
    b.m.state.inInstance = true
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "instance -> range ignored")
end)

test("where=range: inside an instance the provider must have zoned in", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE", "MAGE" }
        m.state.inInstance = true
    end)
    track(b, 1459, { where = "range" })
    -- both mages still outside = different phase -> nothing to ask for yet
    b.m.state.unitPhased.party1 = true
    b.m.state.unitPhased.party2 = true
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "no mage in my instance -> quiet")
    -- one zones in: distance stays irrelevant inside, the phase is what counts
    b.m.state.unitPhased.party2 = nil
    b.m.state.unitRange.party2 = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "mage inside but far -> nag")
    -- the other where rules never look at phase
    b.m.state.unitPhased.party2 = true
    track(b, 1459, { where = "any" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "where=any ignores phase")
    track(b, 1459, { where = "instance" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "where=instance ignores phase")
    -- open world: a phased provider is unreachable even when "in range"
    track(b, 1459, { where = "range" })
    b.m.state.inInstance = false
    b.m.state.unitRange.party2 = true
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "phased provider outside -> quiet")
    -- client without the API -> fail open, exactly like the range check
    b.m.state.inInstance = true
    b.m.UnitPhaseReason = nil
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "no UnitPhaseReason -> shown")
end)

-- live report 2026-11-22: UnitPhaseReason does NOT flag a member still
-- standing outside the dungeon (same phase, other map) - every class's
-- buffs were asked for before that class had zoned in
test("where=range: a provider still outside the dungeon (same phase, other map) is not asked", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE" }
        m.state.inInstance = true
        m.state.unitMap = { player = 1581, party1 = 1436 } -- me in the dungeon, mage in Westfall
    end)
    track(b, 1459, { where = "range" })
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "mage outside -> quiet")
    b.m.state.unitMap.party1 = 1581
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "mage zoned in -> nag")
    -- another floor of the same dungeon: own map, same map group
    b.m.state.unitMap.party1 = 1582
    b.m.state.mapGroups = { [1581] = 7, [1582] = 7 }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "other floor -> still inside")
    -- a dungeon without a uiMap: I have none, the mage outside has one
    b.m.state.unitMap = { player = false, party1 = 1436 }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "no map here, mage on one -> outside")
    b.m.state.unitMap = { player = false, party1 = false }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "both without map -> inside")
    -- the client cannot tell their map -> fail open
    b.m.state.unitMap = { player = 1581, party1 = false }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "their map unknown -> shown")
    b.m.C_Map = nil
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "no C_Map -> shown")
end)

test("where=range gates group bars by member range", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
    end)
    track(b, 1126, { where = "range" })
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1].list), 1, "member in range -> bar entry")
    b.m.state.unitRange.party1 = false
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1].list), 0, "member out of range in open world -> none")
    b.m.state.inInstance = true
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1].list), 1, "instance -> range ignored")
end)

test("raid: no party bars at all", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR", "PRIEST" }
    end)
    track(b, 1126, { where = "any" })
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1].list), 1, "party: member missing MotW")
    b.m.state.inRaid = true
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(members[1], nil, "raid: no bar for party1")
    assertEqual(members[2], nil, "raid: no bar for party2")
    b.m.state.inRaid = false
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1].list), 1, "back to party: bars return")
end)

test("observed aura duration heals the data (durCache)", function()
    local b = druidBoot()
    track(b, 1126)
    b.m.state.buffs = { { name = "Gift of the Wild", duration = 3600, expirationTime = b.m.state.now + 3000 } }
    b.ns.ComputeVisible(b.m.state.now)
    assertEqual(b.ns.ClassDB().durCache[1126], 3600, "seen duration cached")
end)

test("toggle auras (dur 0) never expire, only go missing", function()
    local b = T.boot(function(m)
        m.state.class = "HUNTER"
        m.state.spellNames = { [13165] = "Aspect of the Hawk", [13163] = "Aspect of the Monkey" }
        m.state.spellbook = { "Aspect of the Hawk", "Aspect of the Monkey" }
    end)
    assertEqual(#b.ns.entries, 1, "aspects merge into one entry")
    track(b, 13165)
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "missing", "no aspect -> missing")
    assertEqual(vis[1].spellID, 13165, "no aspect ever seen -> primary icon")

    b.m.state.buffs = { { name = "Aspect of the Monkey", duration = 0, expirationTime = 0 } }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "any aspect -> ok, never expiring")
end)

test("missing icon shows the member that was last active", function()
    local b = T.boot(function(m)
        m.state.class = "HUNTER"
        m.state.spellNames = { [13165] = "Aspect of the Hawk", [13163] = "Aspect of the Monkey" }
        m.state.spellbook = { "Aspect of the Hawk", "Aspect of the Monkey" }
    end)
    track(b, 13165)
    -- run with Monkey, then lose it: the missing icon should be Monkey,
    -- not the arbitrary first-known member (Hawk)
    b.m.state.buffs = { { name = "Aspect of the Monkey", duration = 0, expirationTime = 0 } }
    b.ns.ComputeVisible(b.m.state.now)
    b.m.state.buffs = {}
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].spellID, 13163, "last active member remembered")
    assertEqual(vis[1].icon, "tex:13163", "icon follows the last active member")
end)

-- TBC Anniversary 2.5.6 as the live client reports itself (project id AND
-- all six GetBuildInfo returns, Interface 20506)
local function tbcClient(m)
    m.WOW_PROJECT_ID = 5
    m.GetBuildInfo = function() return "2.5.6", "69795", "Sep 1 2026", 20506, "Version 2.5.6", "Release" end
end

test("tbc lines skipped on era, included on tbc", function()
    local names = {
        [168] = "Frost Armor", [7302] = "Ice Armor", [6117] = "Mage Armor",
        [30482] = "Molten Armor", [1459] = "Arcane Intellect", [23028] = "Arcane Brilliance",
        [604] = "Dampen Magic", [1008] = "Amplify Magic",
    }
    local eraBoot = T.boot(function(m)
        m.state.class = "MAGE"
        m.state.spellNames = names
        m.state.spellbook = { "Frost Armor", "Molten Armor" }
    end)
    assertTrue(eraBoot.ns.entryByKey[30482] == nil, "era: no Molten Armor entry")

    local tbcBoot = T.boot(function(m)
        tbcClient(m)
        m.state.class = "MAGE"
        m.state.spellNames = names
        m.state.spellbook = { "Frost Armor", "Molten Armor" }
    end)
    local molten = tbcBoot.ns.entryByKey[30482]
    assertTrue(molten ~= nil, "tbc: Molten Armor entry exists")
    assertEqual(molten.mutex, "armor", "and joins the armor either/or choice")
end)

test("test mode previews all tracked entries", function()
    local b = druidBoot()
    track(b, 1126)
    track(b, 467)
    b.ns.testMode = true
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 2, "all tracked entries preview")
    assertEqual(vis[1].state, "expiring", "preview shows countdown")
    assertEqual(vis[1].remaining, 180, "fake remaining = threshold")
end)

test("foreign entries: other classes only, groups merge, party-gated", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.spellNames[23028] = "Arcane Brilliance"
        m.state.spellNames[1243] = "Power Word: Fortitude"
        m.state.spellNames[21562] = "Prayer of Fortitude"
    end)
    local int
    for _, e in ipairs(b.ns.foreignEntries) do
        assertTrue(e.provider ~= "DRUID", "own class excluded")
        if e.key == 1459 then int = e end
    end
    assertTrue(int ~= nil, "Arcane Intellect entry exists")
    assertEqual(int.provider, "MAGE", "provider class")
    assertTrue(int.names["Arcane Brilliance"], "group merged")

    track(b, 1459)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "no mage in party -> inert")

    b.m.state.party = { "WARRIOR" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "warrior is no provider")

    b.m.state.party = { "WARRIOR", "MAGE" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "mage present -> armed")
    assertEqual(vis[1].state, "missing")
    assertTrue(vis[1].foreign, "flagged as incoming buff")

    -- Brilliance on me satisfies it; expiring uses MY aura's remaining time
    b.m.state.buffs = { { name = "Arcane Brilliance", duration = 3600, expirationTime = b.m.state.now + 100 } }
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "expiring", "remaining time known for auras on me")
end)

test("dismissed incoming buff stays hidden until the group disbands", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE" }
    end)
    track(b, 1459)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "visible before dismissal")

    b.ns.dismissed[1459] = true -- what the right-click menu does
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "dismissed -> hidden")

    -- roster change within a group keeps the dismissal...
    b.m.state.party = { "MAGE", "PRIEST" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "still dismissed after member joins")

    -- ...leaving the group clears it
    b.m.state.party = {}
    b.m.Fire("GROUP_ROSTER_UPDATE")
    b.m.state.party = { "MAGE" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "fresh group -> tracked again")
end)

test("horde on era sees no paladin buffs; on tbc it does", function()
    local names = { [19740] = "Blessing of Might", [25782] = "Greater Blessing of Might" }
    local function hasPaladin(b)
        for _, e in ipairs(b.ns.foreignEntries) do
            if e.provider == "PALADIN" then return true end
        end
        return false
    end
    local horde = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.faction = "Horde"
        m.state.spellNames = names
    end)
    assertFalse(hasPaladin(horde), "era horde: no blessings")

    local hordeTbc = T.boot(function(m)
        tbcClient(m)
        m.state.class = "DRUID"
        m.state.faction = "Horde"
        m.state.spellNames = names
    end)
    assertTrue(hasPaladin(hordeTbc), "tbc horde: blood elf paladins exist")

    local alliance = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.faction = "Alliance"
        m.state.spellNames = names
    end)
    assertTrue(hasPaladin(alliance), "era alliance: blessings visible")
end)

local BLESSING_NAMES = {
    [19742] = "Blessing of Wisdom", [25894] = "Greater Blessing of Wisdom",
    [20217] = "Blessing of Kings", [25898] = "Greater Blessing of Kings",
    [1038] = "Blessing of Salvation", [25895] = "Greater Blessing of Salvation",
}

local function blessingBoot(party)
    return resetTracking(T.boot(function(m)
        m.state.class = "DRUID"
        for id, n in pairs(BLESSING_NAMES) do m.state.spellNames[id] = n end
        m.state.party = party
    end))
end

test("blessing pool: only as many missing icons as paladins", function()
    local b = blessingBoot({ "PALADIN" })
    track(b, 19742) -- wisdom
    track(b, 20217) -- kings
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "one paladin -> one missing blessing")
    assertEqual(vis[1].entry.key, 19742, "data order: wisdom is default priority")

    -- promote kings to priority 1 -> it takes the slot
    b.ns.PromotePoolEntry("blessing", 20217)
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].entry.key, 20217, "promoted kings shows instead")

    -- an active blessing consumes the paladin, even an UNTRACKED one
    b.m.state.buffs = { { name = "Blessing of Salvation", duration = 300, expirationTime = b.m.state.now + 290 } }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "salv eats the only paladin slot")

    -- second paladin frees a slot again
    b.m.state.party = { "PALADIN", "PALADIN" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "two paladins, one consumed -> one slot")
    assertEqual(vis[1].entry.key, 20217, "highest priority missing shows")
end)

test("blessing pool: expiring active blessing still shows countdown", function()
    local b = blessingBoot({ "PALADIN" })
    track(b, 19742)
    b.m.state.buffs = { { name = "Blessing of Wisdom", duration = 300, expirationTime = b.m.state.now + 5 } }
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "expiring", "active pool buff expires normally")
end)

-- paladin player: Kings / Wisdom / Might known, Kings promoted to priority 1
local function paladinBoot(party)
    local b = resetTracking(T.boot(function(m)
        m.state.class = "PALADIN"
        m.state.spellNames[19740] = "Blessing of Might"
        for id, n in pairs(BLESSING_NAMES) do m.state.spellNames[id] = n end
        m.state.spellbook = { "Blessing of Might", "Blessing of Wisdom", "Blessing of Kings" }
        m.state.party = party
    end))
    track(b, 19742) -- wisdom
    track(b, 20217) -- kings
    b.ns.PromotePoolEntry("blessing", 20217)
    return b
end

test("my blessing pool on party bars: any blessing of mine satisfies a member", function()
    local b = paladinBoot({ "MAGE", "WARRIOR" })
    local function list(i) return b.ns.ComputeGroupVisible(b.m.state.now)[i].list end

    -- unblessed: only my priority 1 nags, not every tracked blessing
    assertEqual(#list(1), 1, "mage: one blessing of mine, not two")
    assertEqual(list(1)[1].entry.key, 20217, "kings is priority 1")

    -- I gave the mage Wisdom instead of Kings: that was my choice -> quiet
    b.m.state.unitBuffs.party1 = { { name = "Blessing of Wisdom", duration = 3600, expirationTime = b.m.state.now + 3000, source = "player" } }
    assertEqual(#list(1), 0, "my wisdom satisfies the mage")

    -- even an UNTRACKED blessing of mine counts (Might on the warrior)
    b.m.state.unitBuffs.party2 = { { name = "Blessing of Might", duration = 3600, expirationTime = b.m.state.now + 3000, source = "player" } }
    assertEqual(#list(2), 0, "my might satisfies the warrior")

    -- my blessing running out still counts down
    b.m.state.unitBuffs.party1[1].expirationTime = b.m.state.now + 5
    b.ns.GetEntryConfig(19742).warn = 60
    assertEqual(list(1)[1] and list(1)[1].state, "expiring", "expiring wisdom still shown")
end)

test("my blessing pool on party bars: another paladin's blessing does not use up mine", function()
    local b = paladinBoot({ "WARRIOR", "PALADIN" })
    local function list(i) return b.ns.ComputeGroupVisible(b.m.state.now)[i].list end
    b.m.state.unitBuffs.party1 = { { name = "Blessing of Might", duration = 3600, expirationTime = b.m.state.now + 3000, source = "party2" } }
    assertEqual(#list(1), 1, "their might leaves my slot free")
    assertEqual(list(1)[1].entry.key, 20217, "my kings still asked for")

    -- they gave Kings: it is on, my next priority takes over (wisdom is
    -- not for warriors by default -> nothing left to nag about)
    b.m.state.unitBuffs.party1[1].name = "Blessing of Kings"
    assertEqual(#list(1), 0, "kings on, wisdom filtered for warriors")
end)

test("my blessing pool on myself: only my own blessing uses my slot", function()
    local b = paladinBoot({ "WARRIOR", "PALADIN" })
    local function vis() return b.ns.ComputeVisible(b.m.state.now) end
    b.m.state.buffs = { { name = "Blessing of Wisdom", duration = 3600, expirationTime = b.m.state.now + 3000, source = "player" } }
    assertEqual(#vis(), 0, "self-cast wisdom satisfies me")

    b.m.state.buffs[1].source = "party2"
    assertEqual(#vis(), 1, "the other paladin's wisdom leaves my slot")
    assertEqual(vis()[1].entry.key, 20217, "kings from me")

    -- no caster = a paladin outside my group (my own casts say "player"),
    -- even when I am the only paladin in it
    b.m.state.buffs[1].source = nil
    assertEqual(#vis(), 1, "unknown caster + other paladin -> not mine")
    b.m.state.party = { "WARRIOR" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#vis(), 1, "unknown caster, only paladin -> still an outsider")
end)

test("my blessing pool on party bars: a blessing from outside the group does not count", function()
    local b = paladinBoot({ "MAGE" })
    local function list(i) return b.ns.ComputeGroupVisible(b.m.state.now)[i].list end
    -- a stranger's Wisdom: no unit token for its caster -> source nil
    b.m.state.unitBuffs.party1 = { { name = "Blessing of Wisdom", duration = 3600, expirationTime = b.m.state.now + 3000 } }
    assertEqual(#list(1), 1, "stranger's wisdom leaves my slot free")
    assertEqual(list(1)[1].entry.key, 20217, "my kings still asked for")
    -- a stranger I happen to target is named -> same answer
    b.m.state.unitBuffs.party1[1].source = "stranger"
    assertEqual(#list(1), 1, "named stranger is not me either")
end)

test("dampen/amplify are a mutex: first tracked wins", function()
    local b = druidBoot(function(m)
        m.state.spellNames[604] = "Dampen Magic"
        m.state.spellNames[1008] = "Amplify Magic"
        m.state.party = { "MAGE" }
    end)
    track(b, 604)
    track(b, 1008) -- stale/legacy double-track
    local vis = b.ns.ComputeVisible(b.m.state.now)
    local seen = {}
    for _, v in ipairs(vis) do seen[v.entry.key] = true end
    assertTrue(seen[604], "dampen (first) evaluated")
    assertFalse(seen[1008], "amplify suppressed by mutex")
end)

-- mage with the armor spells; known = spellbook contents
local function mageArmorBoot(known, raw)
    local b = T.boot(function(m)
        m.state.class = "MAGE"
        m.state.spellNames = {
            [168] = "Frost Armor", [7302] = "Ice Armor", [6117] = "Mage Armor",
        }
        m.state.spellbook = known
    end)
    return raw and b or resetTracking(b)
end

test("armor line upgrades: highest known member is the identity", function()
    local b = mageArmorBoot({ "Frost Armor" })
    assertEqual(b.ns.entryByKey[168].primaryName, "Frost Armor", "pre-30: Frost Armor")

    b = mageArmorBoot({ "Frost Armor", "Ice Armor" })
    assertEqual(b.ns.entryByKey[168].primaryName, "Ice Armor", "Ice known -> Ice is the face")

    -- a stale leveling memory must not bring Frost back (the user report)
    b.ns.ClassDB().lastActive[168] = 168
    track(b, 168)
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].spellID, 7302, "missing icon suggests Ice Armor")
end)

test("armors: frost line default-on, the others an explicit choice", function()
    -- raw boot, defaults apply (mutexDefault carve-out from mutex opt-in)
    local b = mageArmorBoot({ "Frost Armor", "Ice Armor", "Mage Armor" }, true)
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "exactly one armor nag out of the box")
    assertEqual(vis[1].spellID, 7302, "and it is the ice line")

    -- the user picks Mage Armor instead
    b.ns.GetEntryConfig(168).track = false
    b.ns.GetEntryConfig(6117).track = true
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].spellID, 6117, "mage armor nag")

    -- even a stale double-track shows only one (mutex guard)
    b.ns.GetEntryConfig(168).track = nil
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "mutex: only one armor ever nags")

    -- and an active Mage Armor satisfies its own entry
    b.ns.GetEntryConfig(168).track = false
    b.m.state.buffs = { { name = "Mage Armor", duration = 1800, expirationTime = b.m.state.now + 1700 } }
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "chosen armor up -> quiet")
end)

test("armor split migration carries a Mage Armor user over", function()
    local b = mageArmorBoot({ "Frost Armor", "Ice Armor", "Mage Armor" }, true)
    local db = b.ns.ClassDB()
    -- pre-split saved state: the merged entry remembered Mage Armor
    db.lastActive[168] = 6117
    db.armorSplit = nil
    b.ns.MigrateArmorSplit()
    assertEqual(b.ns.GetEntryConfig(6117).track, true, "choice moved to Mage Armor")
    assertEqual(b.ns.GetEntryConfig(168).track, false, "frost line stood down")
    assertEqual(db.lastActive[6117], 6117, "memory follows the entry")
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].spellID, 6117, "nags about Mage Armor now")

    -- one-time: a later user choice is never overridden
    b.ns.GetEntryConfig(168).track = nil
    b.ns.MigrateArmorSplit()
    assertEqual(b.ns.GetEntryConfig(168).track, nil, "flag keeps it from re-running")
end)

test("group bars: my buffs on party members, per-member state", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR", "PRIEST" }
    end)
    track(b, 1126) -- no group override: the Grp flag defaults to ON
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertTrue(members[1] ~= nil and members[2] ~= nil, "both members present")
    assertEqual(#members[1].list, 1, "warrior misses MotW (group default on)")
    assertEqual(members[1].list[1].state, "missing")
    assertEqual(members[1].name, "Party1")

    -- Gift of the Wild on the member satisfies the group entry
    b.m.state.unitBuffs.party1 = { { name = "Gift of the Wild", duration = 0, expirationTime = 0 } }
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 0, "GotW on member -> ok (no remaining known)")

    -- MY MotW on the member exposes remaining time -> expiring works
    b.m.state.unitBuffs.party1 = { { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 100 } }
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(members[1].list[1] and members[1].list[1].state, "expiring")

    -- dead members are skipped entirely
    b.m.state.unitDead.party2 = true
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertTrue(members[2] == nil, "dead member skipped")

    -- without the Group flag nothing is watched on members
    b.ns.GetEntryConfig(1126).group = false
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#(members[1] and members[1].list or {}), 0, "group flag off -> empty")
end)

test("target classes: data defaults filter members, overrides win", function()
    -- mage player: Arcane Intellect defaults to NOT warriors/rogues
    local b = T.boot(function(m)
        m.state.class = "MAGE"
        m.state.spellNames = { [1459] = "Arcane Intellect", [23028] = "Arcane Brilliance" }
        m.state.spellbook = { "Arcane Intellect" }
        m.state.party = { "WARRIOR", "PRIEST" }
    end)
    track(b, 1459)
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 0, "warrior excluded by default (no mana)")
    assertEqual(#members[2].list, 1, "priest included by default")

    -- override: DO int the warrior (weapon-skill leveling)
    b.ns.GetEntryConfig(1459).classes = { WARRIOR = true }
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "override includes warrior")

    -- override: exclude the priest
    b.ns.GetEntryConfig(1459).classes = { PRIEST = false }
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[2].list, 0, "override excludes priest")
end)

test("group preview: four dummy members render bars + name tags", function()
    local b = druidBoot()
    track(b, 1126)
    b.ns.testModeGroup = true
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    for i = 1, 4 do
        assertTrue(members[i].dummy, "dummy member " .. i)
        assertEqual(members[i].name, "Member " .. i)
        assertEqual(#members[i].list, 1, "tracked group buff previewed")
    end
    -- full render path (bar + the "Party member N" tag) in every grow mode
    for _, grow in ipairs({ "RIGHT", "LEFT", "UP", "DOWN" }) do
        b.ns.db.container.grow = grow
        b.ns.UpdateGroupBars(members)
    end
    b.ns.testModeGroup = false
end)

test("tanks only: Thorns goes to the tank once the group has one", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR", "MAGE" }
        m.state.inInstance = true
        m.state.spellbook = { "Thorns" }
    end)
    track(b, 467, { where = "any" })
    b.ns.RefreshTracker()
    local function bars()
        local members = b.ns.ComputeGroupVisible(b.m.state.now)
        return #members[1].list, #members[2].list
    end
    local function ownThorns()
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 467 then return true end
        end
        return false
    end
    local entry
    for _, e in ipairs(b.ns.entries) do if e.key == 467 then entry = e end end
    assertTrue(entry and b.ns.TankOnly(entry, b.ns.GetEntryConfig(467)), "Thorns defaults to tanks only")

    -- no roles picked: everybody, as before
    local w, m = bars()
    assertEqual(w, 1, "no tank: warrior"); assertEqual(m, 1, "no tank: mage")
    assertTrue(ownThorns(), "no tank: on me too")

    -- the warrior is the tank
    b.m.state.roles = { party1 = "TANK", party2 = "DAMAGER", player = "HEALER" }
    w, m = bars()
    assertEqual(w, 1, "tank keeps it"); assertEqual(m, 0, "dps does not")
    assertFalse(ownThorns(), "healer me does not")

    -- I tank in bear form
    b.m.state.roles = { party1 = "DAMAGER", player = "TANK" }
    w, m = bars()
    assertEqual(w, 0, "warrior dps now")
    assertTrue(ownThorns(), "tank me wants it")

    -- unreadable roles: treated as no tank -> everybody
    b.m.state.rolesSecret = true
    w, m = bars()
    assertEqual(w + m, 2, "secret roles fail open")
    b.m.state.rolesSecret = false

    -- switched off per buff
    b.m.state.roles = { party1 = "TANK" }
    b.ns.GetEntryConfig(467).tankOnly = false
    w, m = bars()
    assertEqual(w + m, 2, "rule off: everybody")
end)

test("tanks only: an incoming Thorns only nags the tank", function()
    local b = T.boot(function(m)
        m.state.class = "WARRIOR"
        m.state.spellNames = { [467] = "Thorns" }
        m.state.party = { "DRUID" }
        m.state.inInstance = true
    end)
    track(b, 467, { where = "any" })
    b.ns.RefreshTracker()
    local function nagged()
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 467 then return true end
        end
        return false
    end
    assertTrue(nagged(), "no roles: incoming Thorns nags as before")
    b.m.state.roles = { player = "DAMAGER", party1 = "TANK" }
    assertFalse(nagged(), "dps warrior: the druid tanks")
    b.m.state.roles = { player = "TANK" }
    assertTrue(nagged(), "tank warrior wants it")
end)

local function barSlots(b, i)
    local out = {}
    local bar = b.ns.groupBarFrames[i]
    for j = 1, (bar and bar.iconCount or 0) do
        if bar.icons[j].__shown then out[#out + 1] = bar.icons[j] end
    end
    return out
end

for _, forever in ipairs({ false, true }) do
    local label = forever and "Forever" or "Era"
    test("group bars (" .. label .. "): an out-of-range member's icon turns red", function()
        local b = druidBoot(function(m)
            if forever then m.UseForeverAPI() end
            m.state.party = { "WARRIOR", "MAGE" }
            m.state.inInstance = true
        end)
        track(b, 1126, { where = "range" })
        b.m.state.outOfRange.party2 = true
        b.ns.UpdateGroupBars(b.ns.ComputeGroupVisible(b.m.state.now))
        local s1, s2 = barSlots(b, 1), barSlots(b, 2)
        assertEqual(#s1, 1, "party1 icon")
        assertEqual(#s2, 1, "party2 icon (instance: shown although far)")
        assertFalse(s1[1].outOfRange, "party1 in range")
        assertTrue(s2[1].outOfRange, "party2 out of range")

        b.m.state.outOfRange.party2 = nil -- walked back
        b.ns.UpdateGroupBars(b.ns.ComputeGroupVisible(b.m.state.now))
        assertFalse(barSlots(b, 2)[1].outOfRange, "back in range")

        if forever then -- an unreadable answer never paints red
            b.m.state.rangeSecret = true
            b.m.state.outOfRange.party2 = true
            b.ns.UpdateGroupBars(b.ns.ComputeGroupVisible(b.m.state.now))
            assertFalse(barSlots(b, 2)[1].outOfRange, "secret range -> fail open")
        end
    end)
end

test("group bars: an out-of-visibility member shows NO bar (not 'unbuffed')", function()
    -- live fort report 2026-08-28: beyond ~100 yd UnitBuff returns nothing,
    -- so a fully buffed member across the dungeon rendered as missing
    -- everything (instances skip the 40 yd range gate by design)
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
        m.state.inInstance = true
    end)
    track(b, 1126, { where = "range" })
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "visible unbuffed member -> missing shown")

    b.m.state.unitFar.party1 = true -- walked out of visual range
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertTrue(members[1] == nil, "no aura data -> no bar, like offline/dead")
end)

test("ask message: expiring uses its own template with {time}", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.spellNames[604] = "Dampen Magic"
        m.state.party = { "MAGE" }
    end)
    track(b, 1459)
    track(b, 604)
    -- int still up but expiring, dampen fully missing
    b.m.state.buffs = { { name = "Arcane Intellect", duration = 1800, expirationTime = b.m.state.now + 150 } }

    local names = b.ns.CollectMissingForProvider("MAGE", b.m.state.now, "missing")
    assertEqual(#names, 1, "state filter: only the gone one")
    assertEqual(names[1], "Dampen Magic")
    names = b.ns.CollectMissingForProvider("MAGE", b.m.state.now, "expiring")
    assertEqual(#names, 1, "state filter: only the running-out one")
    assertEqual(names[1], "Arcane Intellect")

    local intEntry
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == 1459 then intEntry = e end
    end
    local msg = b.ns.BuildAskMessage(intEntry, "Arcane Intellect", "expiring", 150)
    assertEqual(msg, "Arcane Intellect runs out in 2m 30s - Party1 rebuff me please?",
        "expiring default template, {time} filled")
    msg = b.ns.BuildAskMessage(intEntry, "Arcane Intellect", "expiring", 45)
    assertTrue(msg:find("runs out in 45s", 1, true) ~= nil, "seconds only")
    msg = b.ns.BuildAskMessage(intEntry, "Arcane Intellect", "expiring", 120)
    assertTrue(msg:find("runs out in 2m ", 1, true) ~= nil, "whole minutes")

    -- missing state keeps the classic message untouched
    msg = b.ns.BuildAskMessage(intEntry, "Dampen Magic", "missing")
    assertEqual(msg, "Missing buff: Dampen Magic - Party1 rebuff me please?")

    -- a {time} tag in a template with no countdown is dropped cleanly
    b.ns.db.askMessage = "Need {buff} {time} please"
    msg = b.ns.BuildAskMessage(intEntry, "Dampen Magic", "missing")
    assertEqual(msg, "Need Dampen Magic please", "tag dropped, no double space")
end)

test("group bars: member auras do not pollute own caches", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
    end)
    track(b, 1126, { group = true })
    b.m.state.unitBuffs.party1 = { { name = "Gift of the Wild", duration = 3600, expirationTime = b.m.state.now + 3000 } }
    b.ns.ComputeGroupVisible(b.m.state.now)
    assertTrue(b.ns.ClassDB().durCache[1126] == nil, "passive eval: no durCache write")
    assertTrue(b.ns.ClassDB().lastActive[1126] == nil, "passive eval: no lastActive write")
end)

test("one ask covers all shown buffs of a provider class", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.spellNames[604] = "Dampen Magic"
        m.state.spellNames[1008] = "Amplify Magic"
        m.state.spellNames[10157] = "Arcane Intellect"
        m.state.spellNames[10174] = "Dampen Magic"
        m.state.party = { "MAGE" }
    end)
    track(b, 1459)
    track(b, 604)
    local names = b.ns.CollectMissingForProvider("MAGE", b.m.state.now)
    assertEqual(#names, 2, "both missing mage buffs collected")
    assertEqual(names[1], "Arcane Intellect")
    assertEqual(names[2], "Dampen Magic")

    local intEntry
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == 1459 then intEntry = e end
    end
    b.ns.db.askMessage = "Missing buffs: {buff} - {player} rebuff me please?"
    local msg = b.ns.BuildAskMessage(intEntry, table.concat(names, ", "))
    assertEqual(msg, "Missing buffs: Arcane Intellect, Dampen Magic - Party1 rebuff me please?")

    -- as sent: the buffs become spell links (tooltip in the reader's language)
    local _, links = b.ns.CollectMissingForProvider("MAGE", b.m.state.now)
    assertEqual(#links, 2, "one link per name")
    msg = b.ns.BuildAskText(intEntry, names, links)
    assertEqual(msg, "Missing buffs: |cff71d5ff|Hspell:10157:0|h[Arcane Intellect]|h|r, "
        .. "|cff71d5ff|Hspell:10174:0|h[Dampen Magic]|h|r - Party1 rebuff me please?",
        "linked ask, top ranks for a level 60 mage")

    -- too long for one chat line with links -> plain names, never a cut link
    b.ns.db.askMessage = string.rep("x", 200) .. " {buff}"
    msg = b.ns.BuildAskText(intEntry, names, links)
    assertEqual(msg, string.rep("x", 200) .. " Arcane Intellect, Dampen Magic", "plain fallback")
    b.ns.db.askMessage = "Missing buffs: {buff} - {player} rebuff me please?"

    -- buffed one of them -> only the other remains in the ask
    b.m.state.buffs = { { name = "Arcane Intellect", duration = 1800, expirationTime = b.m.state.now + 1700 } }
    names = b.ns.CollectMissingForProvider("MAGE", b.m.state.now)
    assertEqual(#names, 1)
    assertEqual(names[1], "Dampen Magic")
end)

test("ask links the rank the asked member can put on me", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.spellNames[23028] = "Arcane Brilliance"
        m.state.party = { "MAGE" }
    end)
    local int
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == 1459 then int = e end
    end
    local function linkFor(mageLvl, myLvl, spellID)
        b.m.state.partyLevels = { mageLvl }
        b.m.state.level = myLvl
        b.m.Fire("GROUP_ROSTER_UPDATE")
        return b.ns.AskLinkSpellID(int, spellID or 1459)
    end
    assertEqual(linkFor(60, 60), 10157, "level 60 mage: rank 5")
    assertEqual(linkFor(30, 60), 1461, "level 30 mage: rank 3 (learned at 28)")
    assertEqual(linkFor(13, 60), 1459, "level 13 mage: rank 1")
    assertEqual(linkFor(60, 15), 1460, "me level 15: nothing above level 25 fits me")
    assertEqual(linkFor(60, 60, 1460), 10157, "any rank id finds its chain")
    assertEqual(linkFor(60, 60, 23028), 23028, "Arcane Brilliance kept when reachable")
    assertEqual(linkFor(45, 60, 23028), 10156, "level 45 mage: Brilliance -> Intellect rank 4")
    assertEqual(b.ns.AskLinkSpellID(int, 99999), 10156, "unknown id: entry lines decide")
end)

test("SetTrackAll: mutex pair gets only ONE member, choice preserved", function()
    local b = druidBoot(function(m)
        m.state.spellNames[604] = "Dampen Magic"
        m.state.spellNames[1008] = "Amplify Magic"
    end)
    -- default: first member (Dampen) wins
    b.ns.SetTrackAll(b.ns.foreignEntries, true)
    assertEqual(b.ns.GetEntryConfig(604).track, true, "dampen tracked")
    assertEqual(b.ns.GetEntryConfig(1008).track, false, "amplify NOT tracked")

    -- an explicit Amplify choice survives a re-run of track-all
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    b.ns.GetEntryConfig(1008).track = true
    b.ns.SetTrackAll(b.ns.foreignEntries, true)
    assertEqual(b.ns.GetEntryConfig(1008).track, true, "amplify choice kept")
    assertEqual(b.ns.GetEntryConfig(604).track, false, "dampen stays off")

    -- untrack-all clears both
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    assertEqual(b.ns.GetEntryConfig(604).track, false)
    assertEqual(b.ns.GetEntryConfig(1008).track, false)
end)

test("ask message: tags resolve, {player} prefers the non-buffer", function()
    local b = blessingBoot({ "PALADIN", "PALADIN" })
    local kings
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == 20217 then kings = e end
    end
    assertTrue(kings ~= nil, "kings entry")

    -- no blessings on me -> first paladin
    b.ns.db.askMessage = "Hey {player}, {buff} please! ({class})"
    local msg = b.ns.BuildAskMessage(kings, "Blessing of Kings")
    assertEqual(msg, "Hey Party1, Blessing of Kings please! (PALADIN)", "first paladin, tags filled")

    -- party1 already blessed me (any pool buff counts) -> ask party2
    b.m.state.buffs = { { name = "Blessing of Wisdom", duration = 300, expirationTime = b.m.state.now + 200, source = "party1" } }
    msg = b.ns.BuildAskMessage(kings, "Blessing of Kings")
    assertEqual(msg, "Hey Party2, Blessing of Kings please! (PALADIN)", "non-buffer preferred")

    -- unattributable source -> fallback to first
    b.m.state.buffs[1].source = nil
    msg = b.ns.BuildAskMessage(kings, "Blessing of Kings")
    assertEqual(msg, "Hey Party1, Blessing of Kings please! (PALADIN)", "source nil -> first")

    -- empty/unset template -> default with {buff} and {player} filled
    b.ns.db.askMessage = nil
    msg = b.ns.BuildAskMessage(kings, "Blessing of Kings")
    assertEqual(msg, "Missing buff: Blessing of Kings - Party1 rebuff me please?", "default template")
end)

test("level gate: low-level providers cannot owe high-level buffs", function()
    local b = blessingBoot({ "PALADIN" })
    track(b, 20217) -- Kings (11-point talent: level 20 at the earliest, as the client data says)
    b.m.state.partyLevels = { 5 }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "level 5 paladin: no Kings nag")

    b.m.state.partyLevels = { 19 }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "level 19: still no Kings nag")

    b.m.state.partyLevels = { 20 }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "level 20: Kings possible")

    -- group entries gate on their LOWEST member line: fortitude needs L1
    -- but Prayer needs L48 - a level 1 priest still owes basic Fortitude
    local b2 = druidBoot(function(m)
        m.state.spellNames[1243] = "Power Word: Fortitude"
        m.state.spellNames[21562] = "Prayer of Fortitude"
        m.state.party = { "PRIEST" }
        m.state.partyLevels = { 1 }
    end)
    track(b2, 1243)
    assertEqual(#b2.ns.ComputeVisible(b2.m.state.now), 1, "L1 priest owes rank-1 Fortitude")
end)

test("talent-buff master switch mutes only talent buffs", function()
    local b = blessingBoot({ "PALADIN" })
    track(b, 20217) -- Kings (talent)
    track(b, 19742) -- Wisdom (trained)
    -- one paladin, none active: highest-priority missing shows (wisdom,
    -- data order); give wisdom so kings gets the slot
    b.m.state.buffs = { { name = "Blessing of Wisdom", duration = 300, expirationTime = b.m.state.now + 250 } }
    b.m.state.party = { "PALADIN", "PALADIN" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "kings missing shows")

    b.ns.ClassDB().talentBuffs = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "talents off -> kings muted")

    -- trained buffs unaffected by the talent switch
    b.m.state.buffs = {}
    local vis = b.ns.ComputeVisible(b.m.state.now)
    local hasWisdom = false
    for _, v in ipairs(vis) do
        if v.entry.key == 19742 then hasWisdom = true end
    end
    assertTrue(hasWisdom, "wisdom (trained) still tracked")
end)

test("foreign master switch silences all incoming buffs", function()
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE" }
    end)
    track(b, 1459)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "tracked + provider -> visible")
    b.ns.ClassDB().foreignEnabled = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "master switch off -> silent")
    assertEqual(b.ns.GetEntryConfig(1459).track, true, "per-row config untouched")
end)

test("ticker and UNIT_AURA drive a display refresh without errors", function()
    local b = druidBoot()
    track(b, 1126)
    b.m.Fire("UNIT_AURA", "player")
    b.m.RunTickers()
    -- reaching this point means Tracker+Display ran against the mock UI
    assertTrue(true)
end)

-- ---------------------------------------------------------------- racials

local RACIAL_NAMES = {
    [1243] = "Power Word: Fortitude",
    [6346] = "Fear Ward",
    [2652] = "Touch of Weakness",
    [18137] = "Shadowguard",
}

test("priest racials: the spellbook gates the own side by race", function()
    -- dwarf priest KNOWS Fear Ward -> tracked like any own buff
    local b = T.boot(function(m)
        m.state.class = "PRIEST"
        m.state.race = "Dwarf"
        m.state.spellNames = RACIAL_NAMES
        m.state.spellbook = { "Power Word: Fortitude", "Fear Ward" }
    end)
    local fw = b.ns.entryByKey[6346]
    assertTrue(fw ~= nil, "dwarf priest: Fear Ward entry")
    assertEqual(fw.dur, 600, "10 min duration")
    assertTrue(fw.others, "castable on others")

    -- troll priest: Fear Ward is simply not in the book -> no entry,
    -- while the troll's own racial resolves normally
    local b2 = T.boot(function(m)
        m.state.class = "PRIEST"
        m.state.race = "Troll"
        m.state.spellNames = RACIAL_NAMES
        m.state.spellbook = { "Power Word: Fortitude", "Shadowguard" }
    end)
    assertTrue(b2.ns.entryByKey[6346] == nil, "troll priest: no Fear Ward entry")
    assertTrue(b2.ns.entryByKey[18137] ~= nil, "troll priest: Shadowguard tracked")
end)

test("incoming Fear Ward needs a DWARF priest, not any priest", function()
    local b = druidBoot(function(m)
        m.state.spellNames[6346] = "Fear Ward"
        m.state.party = { "PRIEST" }
        m.state.partyRaces = { "Troll" }
    end)
    track(b, 6346)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "troll priest is no provider")

    b.m.state.partyRaces = { "Dwarf" }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "dwarf priest -> armed")
    assertEqual(vis[1].entry.key, 6346)
    assertTrue(vis[1].foreign, "incoming buff")

    -- the level floor must be met by the DWARF - a high-level priest of
    -- the wrong race must not vouch for a low-level dwarf
    b.m.state.party = { "PRIEST", "PRIEST" }
    b.m.state.partyRaces = { "Dwarf", "Troll" }
    b.m.state.partyLevels = { 10, 60 }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "lvl 10 dwarf: no Fear Ward yet")

    b.m.state.partyLevels = { 20, 60 }
    b.m.Fire("GROUP_ROSTER_UPDATE")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "lvl 20 dwarf -> armed")
end)

test("racial ask targets the right-race member of the class", function()
    local b = druidBoot(function(m)
        m.state.spellNames[6346] = "Fear Ward"
        m.state.party = { "PRIEST", "PRIEST" }
        m.state.partyRaces = { "Troll", "Dwarf" }
    end)
    track(b, 6346)
    local fw
    for _, e in ipairs(b.ns.foreignEntries) do
        if e.key == 6346 then fw = e end
    end
    assertTrue(fw ~= nil, "foreign Fear Ward entry")
    assertEqual(fw.race, "Dwarf", "race carried onto the entry")
    assertEqual(b.ns.ResolveAskUnit(fw), "party2", "asks the dwarf, not the troll")

    -- where=range: only the DWARF's range counts in the open world
    track(b, 6346, { where = "range" })
    b.m.state.unitRange.party2 = false
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "dwarf out of range -> quiet")
    b.m.state.unitRange.party2 = true
    b.m.state.unitRange.party1 = false -- the troll's range is irrelevant
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "dwarf in range -> nag")
end)

test("Touch of Weakness: self-only, and the token is 'Scourge'", function()
    -- data must carry the raceFile token "Scourge" - UnitRace never
    -- returns "Undead" on any client locale
    local tow
    local b = T.boot(function(m)
        m.state.class = "PRIEST"
        m.state.race = "Scourge"
        m.state.faction = "Horde"
        m.state.spellNames = RACIAL_NAMES
        m.state.spellbook = { "Touch of Weakness" }
    end)
    for _, line in ipairs(b.ns.BUFF_LINES.PRIEST) do
        if line.id == 2652 then tow = line end
    end
    assertTrue(tow ~= nil, "Touch of Weakness line present")
    assertEqual(tow.race, "Scourge", "raceFile token, not 'Undead'")
    assertTrue(not tow.others, "self maintenance buff, never an incoming nag")

    -- undead priest tracks it like any own buff (default-on)
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "missing out of the box")
    assertEqual(vis[1].entry.key, 2652)
    b.m.state.buffs = { { name = "Touch of Weakness", duration = 600, expirationTime = b.m.state.now + 500 } }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "active -> quiet")

    -- and it never becomes a foreign entry for anyone (self-only)
    local b2 = druidBoot(function(m)
        m.state.spellNames[2652] = "Touch of Weakness"
        m.state.faction = "Horde"
    end)
    for _, e in ipairs(b2.ns.foreignEntries) do
        assertTrue(e.key ~= 2652, "no foreign Touch of Weakness")
    end
end)

test("opposing faction's racials are not even listed (era)", function()
    -- horde character: no dwarves in your groups, ever -> no Fear Ward row
    local function hasFearWard(b)
        for _, e in ipairs(b.ns.foreignEntries) do
            if e.key == 6346 then return true end
        end
        return false
    end
    local horde = T.boot(function(m)
        m.state.class = "WARRIOR"
        m.state.faction = "Horde"
        m.state.spellNames = { [6346] = "Fear Ward" }
    end)
    assertFalse(hasFearWard(horde), "era horde: no Fear Ward entry")

    local alliance = T.boot(function(m)
        m.state.class = "WARRIOR"
        m.state.faction = "Alliance"
        m.state.spellNames = { [6346] = "Fear Ward" }
    end)
    assertTrue(hasFearWard(alliance), "era alliance: Fear Ward listed")
end)

test("heartbeat ticker registers at login (live-client regression)", function()
    -- on the era client a failed RegisterEvent once aborted OnLogin before
    -- the ticker was created -> frozen countdowns and stale buff state
    local b = druidBoot()
    assertTrue(b.ns.ticker ~= nil, "ns.ticker set")
    assertTrue(#b.m.__tickers >= 1, "C_Timer ticker registered")

    -- buff state changes are picked up by the heartbeat alone
    track(b, 1126)
    b.m.state.buffs = { { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 } }
    b.m.RunTickers()
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "buffed -> icon gone on tick")
end)
