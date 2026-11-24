-- Clickable icons vs. display only (ns.ClicksEnabled): secure click targets
-- are the ONLY reason icons keep fixed slots during a fight. WoW Forever is
-- ALWAYS display only (user decision 2026-11-22: no click option there);
-- its icons always pack from the first position, mid-fight included.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local NAMES = { [465] = "Devotion Aura", [25780] = "Righteous Fury" }

local function paladin(forever, setup)
    local b = T.boot(function(m)
        if forever then m.UseForeverAPI() end
        m.state.class = "PALADIN"
        m.state.spellNames = NAMES
        m.state.spellbook = { "Devotion Aura", "Righteous Fury" }
        if setup then setup(m) end
    end)
    return b
end

-- the container's icon slots in creation order = slot index
local function slots(b)
    local out = {}
    for _, f in ipairs(b.m.__frames) do
        if f.__parent and f.__parent.__name == "UnbuffedContainer" and f.badge then
            out[#out + 1] = f
        end
    end
    return out
end

local function armedTargets(b)
    local out = {}
    for _, f in ipairs(b.m.__frames) do
        if f.__protected and f.__attr and (f.__attr.spell or f.__attr.macrotext) then out[#out + 1] = f end
    end
    return out
end

local function enterCombat(b, secret)
    b.m.state.combat = true
    b.m.state.aurasSecret = secret or false
    b.m.Fire("PLAYER_REGEN_DISABLED")
end

test("clicks: on by default on Era, never on Forever", function()
    local era, forever = paladin(false), paladin(true)
    assertTrue(era.ns.ClicksEnabled(), "era default")
    assertFalse(forever.ns.ClicksEnabled(), "forever default")
    era.ns.db.clickable = false
    forever.ns.db.clickable = true -- e.g. left over from the old opt-in
    assertFalse(era.ns.ClicksEnabled(), "explicit choice wins on era")
    assertFalse(forever.ns.ClicksEnabled(), "no click option on forever at all")
end)

test("forever: a left-over opt-in builds no secure button, the slash command refuses", function()
    local b = paladin(true)
    b.ns.db.clickable = true
    b.ns.RefreshTracker()
    for _, f in ipairs(b.m.__frames) do
        assertFalse(f.__protected, "no SecureActionButton on Forever")
    end
    b.m.SlashCmdList["UNBUFFED"]("clicks on")
    assertFalse(b.ns.ClicksEnabled(), "still display only")
end)

test("display only: no click target is ever armed", function()
    local b = paladin(true)
    b.ns.RefreshTracker()
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 2, "aura + fury missing")
    assertEqual(#armedTargets(b), 0, "nothing to click, nothing protected")
    assertEqual(b.ns.slotPlan, nil, "no frozen slot plan")
end)

test("display only: icons pack from the first position mid-fight", function()
    local b = paladin(true)
    b.ns.RefreshTracker()
    local s = slots(b)
    assertEqual(s[1].entryKey, 465, "slot 1: Devotion Aura")
    assertEqual(s[2].entryKey, 25780, "slot 2: Righteous Fury")
    assertTrue(s[1].__shown and s[2].__shown, "both shown")

    enterCombat(b, true)
    b.m.state.buffs = { { name = "Devotion Aura" } } -- aura back up (unreadable)
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 465)
    s = slots(b)
    assertEqual(s[1].entryKey, 25780, "Righteous Fury moved up to the first position")
    assertTrue(s[1].__shown, "first slot shown")
    assertFalse(s[2].__shown, "no gap, no leftover second icon")
end)

test("clickable (Era): the same fight keeps Righteous Fury pinned to its slot", function()
    local b = paladin(false)
    b.ns.RefreshTracker()
    assertTrue(#armedTargets(b) >= 2, "targets armed out of combat")
    enterCombat(b)
    b.m.state.buffs = { { name = "Devotion Aura" } } -- aura back up mid-fight
    b.m.Fire("UNIT_AURA", "player")
    local s = slots(b)
    assertFalse(s[1].__shown, "slot 1 stays empty - its click target cannot move mid-fight")
    assertTrue(s[2].__shown, "slot 2 keeps showing")
    assertEqual(s[2].entryKey, 25780, "Righteous Fury where the target was armed for it")
end)

test("clickable (Era): targets act on release", function()
    local era = paladin(false)
    era.ns.RefreshTracker()
    assertEqual(table.concat(armedTargets(era)[1].__clicks, ","), "AnyUp", "classic acts on release")
end)

test("switching to display only disarms the existing targets", function()
    local b = paladin(false)
    b.ns.RefreshTracker()
    assertTrue(#armedTargets(b) >= 2, "armed")
    b.ns.db.clickable = false
    b.ns.RefreshTracker()
    assertEqual(#armedTargets(b), 0, "disarmed out of combat")
    for _, f in ipairs(b.m.__frames) do
        if f.__protected then assertFalse(f.__mouse, "and click-dead") end
    end
end)

test("display only: a buff cast on a party member by hand is attributed by the send event", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "DRUID"
        m.state.spellNames = { [1126] = "Mark of the Wild" }
        m.state.spellbook = { "Mark of the Wild" }
        m.state.party = { "WARRIOR", "MAGE" }
    end)
    b.ns.GetEntryConfig(1126).where = "any"
    b.ns.RefreshTracker()
    enterCombat(b, true)
    local members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "party1 unbuffed")
    assertEqual(#members[2].list, 1, "party2 unbuffed")

    -- a cast that went to a stranger changes nothing
    b.m.Fire("UNIT_SPELLCAST_SENT", "player", "Stranger", "guid-1", 1126)
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-1", 1126)
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "target outside the party: unknown")

    -- the send event names Party2 -> only that member counts as buffed
    b.m.state.unitBuffs.party2 = { { name = "Mark of the Wild", duration = 3600, expirationTime = b.m.state.now + 3600 } }
    b.m.Fire("UNIT_SPELLCAST_SENT", "player", "Party2", "guid-2", 1126)
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-2", 1126)
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[2].list, 0, "party2 buffed")
    assertEqual(#members[1].list, 1, "party1 still missing it")

    -- a secret target name is ignored without touching it
    b.m.Fire("UNIT_SPELLCAST_SENT", "player", b.m.SECRET, "guid-3", 1126)
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-3", 1126)
    members = b.ns.ComputeGroupVisible(b.m.state.now)
    assertEqual(#members[1].list, 1, "secret target: unknown")
end)
