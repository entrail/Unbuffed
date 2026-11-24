-- Paladin seals: ONE "any seal" entry, checked in combat only by default.
-- Era reads the aura live (Judgement consumes the seal there); Forever
-- hides auras mid-fight and times the 30 s from my own cast instead.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local NAMES = {
    [20154] = "Seal of Righteousness", [21082] = "Seal of the Crusader",
    [20375] = "Seal of Command", [1311649] = "Seal of Fury",
    [20271] = "Judgement", [465] = "Devotion Aura",
}

local function paladin(forever, setup)
    return T.boot(function(m)
        if forever then m.UseForeverAPI() end
        m.state.class = "PALADIN"
        m.state.spellNames = NAMES
        m.state.spellbook = { "Seal of Righteousness", "Seal of the Crusader", "Seal of Fury", "Devotion Aura" }
        if setup then setup(m) end
    end)
end

local function enterCombat(b, secret)
    b.m.state.combat = true
    b.m.state.aurasSecret = secret or false
    b.m.Fire("PLAYER_REGEN_DISABLED")
end

local function seal(b)
    for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
        if v.entry.key == 20154 then return v end
    end
    return nil
end

test("seals: one entry for all seals; Seal of Fury exists on Forever only", function()
    local era = paladin(false)
    local entry = era.ns.entryByKey[20154]
    assertTrue(entry ~= nil, "seal entry, keyed by the first member")
    assertTrue(entry.names["Seal of the Crusader"], "any seal satisfies it")
    assertTrue(entry.names["Seal of Command"], "talent seal counts when someone has it")
    assertFalse(entry.names["Seal of Fury"], "no Seal of Fury on Era")
    assertEqual(era.ns.entryByKey[21082], nil, "no second entry for another seal")
    assertEqual(entry.dur, 30, "30 s")

    local forever = paladin(true)
    assertTrue(forever.ns.entryByKey[20154].names["Seal of Fury"], "Seal of Fury on Forever")
end)

test("seals: a fresh config checks them in combat only and warns at 5 s", function()
    local b = paladin(false)
    assertEqual(b.ns.GetEntryConfig(20154).combat, "combat", "combat-only by default")
    assertEqual(b.ns.GetEntryConfig(465).combat, "always", "other buffs keep the old default")
    assertEqual(seal(b), nil, "no nagging out of combat")

    enterCombat(b)
    assertEqual(seal(b).state, "missing", "fight without a seal")
    b.m.state.buffs = { { name = "Seal of the Crusader", duration = 30, expirationTime = b.m.state.now + 20 } }
    assertEqual(seal(b), nil, "sealed")
    b.m.state.now = b.m.state.now + 16 -- 4 s left
    assertEqual(seal(b).state, "expiring", "5 s threshold, not the 10 s duration tier")
    assertEqual(seal(b).spellID, 21082, "the icon is the seal in use")

    -- the rule stays the user's to change
    b.m.state.buffs = {}
    b.m.state.combat = false
    b.m.Fire("PLAYER_REGEN_ENABLED")
    b.ns.GetEntryConfig(20154).combat = "always"
    assertEqual(seal(b).state, "missing", "always = also out of combat")
end)

test("seals on era: Judgement consuming the seal is simply seen", function()
    local b = paladin(false, function(m)
        m.state.buffs = { { name = "Seal of Righteousness", duration = 30, expirationTime = m.state.now + 25 } }
    end)
    enterCombat(b)
    assertEqual(seal(b), nil, "sealed")
    b.m.state.buffs = {} -- judged
    assertEqual(seal(b).state, "missing", "live read: gone at once")
end)

test("seals on forever: same-named damage procs never restart the timer", function()
    -- live report 2026-09-19: a seal running out mid-fight raised no icon.
    -- Every melee swing fires a hidden proc spell that carries the seal's
    -- exact NAME through the same cast event; only book spell ids count.
    local b = paladin(true, function(m)
        m.state.spellNames[25742] = "Seal of Righteousness" -- the per-swing proc
    end)
    b.ns.ComputeVisible(b.m.state.now)
    enterCombat(b, true)
    b.m.state.buffs = { { name = "Seal of Righteousness", duration = 30, expirationTime = b.m.state.now + 30 } }
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 20154) -- the real cast
    assertEqual(seal(b), nil, "sealed")
    for swing = 1, 12 do -- 36 s of swinging
        b.m.state.now = b.m.state.now + 3
        b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 25742)
    end
    local v = seal(b)
    assertTrue(v ~= nil, "the seal ran out although procs kept firing")
    assertEqual(v.state, "missing", "and is reported missing")

    -- a proc alone must not conjure a seal either
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 25742)
    assertEqual(seal(b).state, "missing", "proc is not a cast")
    -- ... while the real spell still counts
    b.m.state.buffs = { { name = "Seal of Righteousness", duration = 30, expirationTime = b.m.state.now + 30 } }
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 20154)
    assertEqual(seal(b), nil, "real recast clears it")
end)

test("seals on forever: timed from my own cast while auras are secret", function()
    local b = paladin(true)
    b.ns.ComputeVisible(b.m.state.now) -- last readable scan: no seal
    enterCombat(b, true)
    assertEqual(seal(b).state, "missing", "pulled without a seal")

    b.m.state.buffs = { { name = "Seal of the Crusader", duration = 30, expirationTime = b.m.state.now + 30 } }
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 21082)
    assertEqual(seal(b), nil, "sealing mid-fight clears the icon")

    -- Judgement does NOT consume the seal on Forever
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 20271)
    assertEqual(seal(b), nil, "still sealed after judging")

    b.m.state.now = b.m.state.now + 26
    local v = seal(b)
    assertEqual(v.state, "expiring", "4 s left")
    assertEqual(v.spellID, 21082, "suggests the seal I was using")

    -- swapping seals replaces the old one and restarts the 30 s
    b.m.state.buffs = { { name = "Seal of Fury", duration = 30, expirationTime = b.m.state.now + 30 } }
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 1311649)
    assertEqual(seal(b), nil, "fresh seal")
    -- only ONE seal can be active (the game says so on every client): the
    -- snapshot must not keep the old seal next to the new one
    local auras = b.ns.ScanUnitAuras("player", b.m.state.now)
    assertTrue(auras["Seal of Fury"] ~= nil, "the new seal is recorded")
    assertEqual(auras["Seal of the Crusader"], nil, "the old seal is gone, not kept alongside")
    b.m.state.now = b.m.state.now + 31
    assertEqual(seal(b).state, "missing", "ran out")
    assertEqual(seal(b).spellID, 1311649, "suggests Seal of Fury now")
end)
