-- Lines every class can have (ns.GENERAL_LINES): the shared minimap
-- tracking entry (professions, dwarf racial + the class tracks) and the
-- food buff. Tracking is read from the C_Minimap mock (state.tracking),
-- food from the aura list like any buff.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local NAMES = {
    [2383] = "Find Herbs", [2580] = "Find Minerals", [2481] = "Find Treasure",
    [43308] = "Find Fish",
    [1494] = "Track Beasts", [19883] = "Track Humanoids",
    [5502] = "Sense Undead", [5500] = "Sense Demons",
    [19705] = "Well Fed", [18192] = "Increased Agility",
    [6673] = "Battle Shout", [465] = "Devotion Aura",
}

local function boot(class, book, setup)
    return T.boot(function(m)
        m.state.class = class
        m.state.spellNames = NAMES
        m.state.spellbook = book
        if setup then setup(m) end
    end)
end

local function find(b, pred)
    for _, e in ipairs(b.ns.entries) do
        if pred(e) then return e end
    end
end
local function trackingEntry(b) return find(b, function(e) return e.tracking end) end
local function foodEntry(b) return find(b, function(e) return e.consumable end) end

local function visibleKeys(b)
    local out = {}
    for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do out[v.entry.key] = v end
    return out
end

test("general: tracking exists only with its profession / race / class", function()
    local w = boot("WARRIOR", { "Battle Shout" })
    assertTrue(trackingEntry(w) == nil, "warrior without professions: no tracking entry")

    local herb = boot("WARRIOR", { "Battle Shout", "Find Herbs" })
    local e = trackingEntry(herb)
    assertTrue(e ~= nil, "herbalist gets the tracking entry")
    assertEqual(e.key, 2383, "shared key = first general line")
    assertEqual(e.primaryName, "Find Herbs")
    assertTrue(e.displayName ~= nil, "row label 'Tracking'")

    local dwarf = boot("WARRIOR", { "Battle Shout", "Find Treasure" })
    assertEqual(trackingEntry(dwarf).primaryName, "Find Treasure", "dwarf racial alone")
end)

test("general: hunter tracks and professions merge into ONE entry", function()
    local b = boot("HUNTER", { "Track Beasts", "Track Humanoids", "Find Minerals" })
    local count = 0
    for _, e in ipairs(b.ns.entries) do if e.tracking then count = count + 1 end end
    assertEqual(count, 1, "one tracking entry")
    local e = trackingEntry(b)
    assertEqual(e.key, 2383, "same key for every class")
    assertTrue(e.names["Track Beasts"] and e.names["Find Minerals"], "members from both lists")
    assertEqual(e.primaryName, "Find Minerals", "first KNOWN member")
end)

test("general: tracking missing until any member runs, suggests the last one", function()
    local b = boot("HUNTER", { "Track Beasts", "Track Humanoids", "Find Herbs" })
    local key = trackingEntry(b).key
    local v = visibleKeys(b)[key]
    assertTrue(v ~= nil and v.state == "missing", "no tracking active -> missing")

    b.m.state.tracking = {
        { name = "Find Herbs", spellID = 2383, active = false },
        { name = "Track Humanoids", spellID = 19883, active = true },
    }
    assertTrue(visibleKeys(b)[key] == nil, "Track Humanoids active satisfies it")

    b.m.state.tracking[2].active = false
    v = visibleKeys(b)[key]
    assertEqual(v.spellID, 19883, "missing icon suggests the one used last")

    -- Forever lists some tracking under another spell id: the name matches
    b.m.state.tracking = { { name = "Track Beasts", spellID = 1284017, active = true } }
    assertTrue(visibleKeys(b)[key] == nil, "matched by name")
end)

test("general: tracking stays readable while auras are unknown", function()
    local b = boot("WARRIOR", { "Battle Shout", "Find Minerals" })
    local key = trackingEntry(b).key
    -- no aura data at all (Forever, never scanned): only weapon + tracking
    b.ns.ScanUnitAuras = function() return nil, true end
    assertTrue(visibleKeys(b)[key] ~= nil, "tracking evaluated without aura data")
end)

test("general: Sense Undead / Sense Demons alone stay opt-in", function()
    local pal = boot("PALADIN", { "Devotion Aura", "Sense Undead" })
    local e = trackingEntry(pal)
    assertTrue(e ~= nil and e.optIn, "paladin with only Sense Undead: opt-in")
    assertFalse(pal.ns.IsTracked(e, pal.ns.GetEntryConfig(e.key)), "unticked by default")

    local miner = boot("PALADIN", { "Devotion Aura", "Sense Undead", "Find Minerals" })
    e = trackingEntry(miner)
    assertFalse(e.optIn, "a profession tracking switches it on")
    assertTrue(miner.ns.IsTracked(e, miner.ns.GetEntryConfig(e.key)), "tracked by default")
end)

test("general: Well Fed for everyone, checked everywhere by default", function()
    local b = boot("WARRIOR", { "Battle Shout" })
    local e = foodEntry(b)
    assertTrue(e ~= nil, "food entry without any spell")
    assertEqual(e.key, 19705)
    local v = visibleKeys(b)[e.key]
    assertTrue(v ~= nil and v.state == "missing", "open world: missing (XP bonus while questing)")
    assertEqual(b.ns.GetEntryConfig(e.key).combat, "nocombat", "fresh config: out of combat only")
    b.ns.inCombat = true
    assertTrue(visibleKeys(b)[e.key] == nil, "quiet mid-fight - nobody can eat")
    b.ns.inCombat = false

    b.ns.GetEntryConfig(e.key).where = "instance" -- the max-level choice
    assertTrue(visibleKeys(b)[e.key] == nil, "instance-only: quiet outside")
    b.m.state.inInstance = true
    v = visibleKeys(b)[e.key]
    assertTrue(v ~= nil and v.state == "missing", "instance-only: missing inside")

    b.m.state.buffs = { { name = "Increased Agility", duration = 600, expirationTime = b.m.state.now + 500 } }
    assertTrue(visibleKeys(b)[e.key] == nil, "differently named food buff counts")
    b.m.state.buffs = { { name = "Well Fed", duration = 900, expirationTime = b.m.state.now + 30 } }
    v = visibleKeys(b)[e.key]
    assertTrue(v ~= nil and v.state == "expiring", "expiring at the 60 s tier")
end)

test("general: Well Fed icon never arms a spell click", function()
    local b = boot("WARRIOR", { "Battle Shout" }, function(m) m.state.inInstance = true end)
    b.ns.RefreshTracker()
    local shout = false
    for _, f in ipairs(b.m.__frames) do
        local spell = f.__attr and f.__attr.spell
        assertTrue(spell ~= "Well Fed", "food must not be cast")
        if spell == "Battle Shout" then shout = true end
    end
    assertTrue(shout, "the castable neighbour is armed (the check is live)")
end)

-- "Not in major cities" (cfg.noCity): an extra AND rule on top of
-- when/where, by the player's uiMap id
test("general: 'not in major cities' silences an entry in a capital only", function()
    local b = boot("WARRIOR", { "Battle Shout" })
    local cfg = b.ns.GetEntryConfig(6673)
    assertTrue(visibleKeys(b)[6673] ~= nil, "Battle Shout missing")

    b.m.state.unitMap.player = 1455 -- Ironforge
    assertTrue(visibleKeys(b)[6673] ~= nil, "rule off: shown in the city too")
    cfg.noCity = true
    assertTrue(visibleKeys(b)[6673] == nil, "rule on: quiet in Ironforge")
    b.m.state.unitMap.player = 1426 -- Dun Morogh
    assertTrue(visibleKeys(b)[6673] ~= nil, "rule on: back outside the city")

    -- AND with the other rules: instance-only stays quiet outside anyway
    cfg.where = "instance"
    assertTrue(visibleKeys(b)[6673] == nil, "where rule still applies")
end)

test("general: city rule also gates incoming buffs", function()
    local b = boot("WARRIOR", { "Battle Shout" }, function(m)
        m.state.spellNames[1243] = "Power Word: Fortitude"
        m.state.party = { "PRIEST" }
        m.state.partyLevels = { 60 }
    end)
    b.ns.UpdatePartyClasses()
    local fort = b.ns.GetEntryConfig(1243)
    fort.track = true
    local function fortShown()
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 1243 then return true end
        end
        return false
    end
    fort.where = "any" -- rule out the range gate: only the city rule may decide
    b.m.state.unitMap.player = 1454 -- Orgrimmar
    assertTrue(fortShown(), "incoming Fortitude missing, city rule off")
    fort.noCity = true
    assertFalse(fortShown(), "incoming buff quiet in a capital")
    b.m.state.unitMap.player = 1411 -- Durotar
    assertTrue(fortShown(), "back outside the city")
end)

-- Forever (Retail engine): profession spells are NOT in any skill line,
-- they sit on the spellbook's Professions page. A warlock has no class
-- tracking before Sense Demons (24), so the profession alone must build
-- the entry (user report 2026-11-30: warlock miner saw no tracking row).
test("general: Forever - profession tracking from the Professions page alone", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "WARLOCK"
        m.state.spellNames = NAMES
        m.state.spellbook = { "Battle Shout" } -- stand-in class spell
        m.state.professionSpells = { "Find Minerals" }
    end)
    local e = trackingEntry(b)
    assertTrue(e ~= nil, "miner warlock gets the tracking entry")
    assertEqual(e.primaryName, "Find Minerals")
    assertEqual(b.ns.bookSlots["Find Minerals"], 2, "slot after the skill-line items")
    assertFalse(e.optIn, "a profession switches it on by default")
end)

test("general: tracking line known by exact spell id when the book has no slot", function()
    local b = boot("WARLOCK", { "Battle Shout" }, function(m)
        m.state.playerSpells[2580] = true -- Find Minerals, e.g. no profession API
    end)
    local e = trackingEntry(b)
    assertTrue(e ~= nil, "IsPlayerSpell gate")
    assertEqual(e.primaryName, "Find Minerals")
    local w = boot("WARLOCK", { "Battle Shout" })
    assertTrue(trackingEntry(w) == nil, "no profession: still no entry")
end)
