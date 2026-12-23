-- Group roles and receiver filters: the "Tanks" rule (cfg.tankOnly, Thorns
-- defaults to instances only), noRoles (Might skips healers) and the class
-- defaults (noTargets) now also holding for buffs I RECEIVE.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local function hasOwn(b, key)
    for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
        if v.entry.key == key then return true end
    end
    return false
end

local function barCount(b, i)
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    return members[i] and #members[i].list or 0
end

local function trackOnly(b, key, cfg)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    local c = b.ns.GetEntryConfig(key)
    c.track = true
    c.where = "any"
    for k, v in pairs(cfg or {}) do c[k] = v end
    b.ns.RefreshTracker()
    return c
end

local function druid(setup)
    return T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = { [467] = "Thorns" }
        m.state.spellbook = { "Thorns" }
        m.state.party = { "WARRIOR", "MAGE" }
        m.state.roles = { party1 = "TANK", party2 = "DAMAGER", player = "HEALER" }
        if setup then setup(m) end
    end)
end

test("tanks rule: Thorns defaults to tank-only inside instances, everyone outside", function()
    local b = druid()
    trackOnly(b, 467)
    local entry = b.ns.entryByKey[467]
    assertEqual(b.ns.TankOnly(entry, b.ns.GetEntryConfig(467)), "instance", "default")

    -- open world: everybody, me included
    assertEqual(barCount(b, 1), 1, "world: tank")
    assertEqual(barCount(b, 2), 1, "world: dps")
    assertTrue(hasOwn(b, 467), "world: me")

    b.m.state.inInstance = true
    assertEqual(barCount(b, 1), 1, "instance: tank")
    assertEqual(barCount(b, 2), 0, "instance: dps skipped")
    assertFalse(hasOwn(b, 467), "instance: healer me skipped")
end)

test("tanks rule: 'everywhere' and 'everyone' choices", function()
    local b = druid()
    local cfg = trackOnly(b, 467, { tankOnly = "always" })
    assertEqual(barCount(b, 2), 0, "always: dps skipped in the open world")
    assertEqual(barCount(b, 1), 1, "always: tank kept")
    cfg.tankOnly = false
    b.m.state.inInstance = true
    assertEqual(barCount(b, 2), 1, "off: dps in an instance too")
    cfg.tankOnly = true -- dev saves of the unreleased checkbox
    assertEqual(barCount(b, 2), 0, "legacy true = always")
end)

test("tanks rule: never applies to self-only buffs", function()
    local b = druid(function(m)
        m.state.spellNames = { [467] = "Thorns", [16864] = "Omen of Clarity" }
        m.state.spellbook = { "Thorns", "Omen of Clarity" }
    end)
    trackOnly(b, 16864, { tankOnly = "always" })
    assertFalse(b.ns.TankOnly(b.ns.entryByKey[16864], b.ns.GetEntryConfig(16864)), "self-only: off")
    assertTrue(hasOwn(b, 16864), "healer me still gets my self buff")
end)

local function paladin(setup)
    return T.boot(function(m)
        m.state.class = "PALADIN"
        m.state.spellNames = { [19740] = "Blessing of Might" }
        m.state.spellbook = { "Blessing of Might" }
        m.state.party = { "DRUID", "SHAMAN" }
        m.state.faction = "Alliance"
        if setup then setup(m) end
    end)
end

test("noRoles: Might skips healers on the bars and on me", function()
    local b = paladin()
    trackOnly(b, 19740)
    assertEqual(barCount(b, 1), 1, "no roles: druid gets Might")
    assertTrue(hasOwn(b, 19740), "no roles: me too")

    b.m.state.roles = { party1 = "HEALER", party2 = "DAMAGER", player = "HEALER" }
    assertEqual(barCount(b, 1), 0, "resto druid skipped")
    assertEqual(barCount(b, 2), 1, "enhancement shaman kept")
    assertFalse(hasOwn(b, 19740), "holy me skipped")
end)

test("incoming: class defaults and roles hold for buffs I receive", function()
    -- a rogue is not nagged about Arcane Intellect
    local rogue = T.boot(function(m)
        m.state.class = "ROGUE"
        m.state.spellNames = { [1459] = "Arcane Intellect" }
        m.state.party = { "MAGE" }
    end)
    trackOnly(rogue, 1459)
    assertFalse(hasOwn(rogue, 1459), "rogue: no AI nag")

    local mage = T.boot(function(m)
        m.state.class = "WARLOCK"
        m.state.spellNames = { [1459] = "Arcane Intellect" }
        m.state.party = { "MAGE" }
    end)
    trackOnly(mage, 1459)
    assertTrue(hasOwn(mage, 1459), "warlock: AI wanted")
    -- the per-buff class override still wins
    mage.ns.GetEntryConfig(1459).classes = { WARLOCK = false }
    assertFalse(hasOwn(mage, 1459), "override: off")

    -- a resto druid is not nagged about Might
    local resto = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = { [19740] = "Blessing of Might" }
        m.state.party = { "PALADIN" }
        m.state.faction = "Alliance"
    end)
    trackOnly(resto, 19740)
    assertTrue(hasOwn(resto, 19740), "no role: Might wanted")
    resto.m.state.roles = { player = "HEALER" }
    assertFalse(hasOwn(resto, 19740), "healer: no Might nag")
end)
