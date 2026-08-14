-- Click-to-buff tests (US-57): the combat options, and what the secure click
-- targets are actually armed with. Casting goes through SecureActionButtons,
-- so "is this clickable right now" is three questions - does the target
-- carry the right spell/macro (settable out of combat only), is its mouse on
-- (frozen once a fight starts - EnableMouse is protected in combat now), and
-- is the insecure blocker above it standing down (the one gate that still
-- flips mid-fight).
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local function druidBoot(setup)
    local b = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = {
            [1126] = "Mark of the Wild",
            [21849] = "Gift of the Wild",
            [467] = "Thorns",
            [16864] = "Omen of Clarity",
        }
        m.state.spellbook = { "Mark of the Wild", "Gift of the Wild", "Thorns", "Omen of Clarity" }
        if setup then setup(m) end
    end)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    return b
end

local function track(b, key)
    b.ns.GetEntryConfig(key).track = true
end

-- combat transitions like the live client: PLAYER_REGEN_DISABLED fires
-- BEFORE lockdown engages (the addon's last chance to touch secure frames),
-- PLAYER_REGEN_ENABLED after it lifts
local function enterCombat(b)
    b.m.Fire("PLAYER_REGEN_DISABLED")
    b.m.state.combat = true
end
local function leaveCombat(b)
    b.m.state.combat = false
    b.m.Fire("PLAYER_REGEN_ENABLED")
end

-- every secure click target of a kind ("spell" = own bar, "macro" = party bars)
local function targets(b, kind)
    local out = {}
    for _, f in ipairs(b.m.__frames) do
        if f.__attr and f.__attr.type == kind then out[#out + 1] = f end
    end
    return out
end

-- ... the ones carrying a spell/macro at all (armed, maybe not clickable) ...
local function armed(b, kind, attr)
    local out = {}
    for _, f in ipairs(targets(b, kind)) do
        if f.__attr[attr] then out[#out + 1] = f.__attr[attr] end
    end
    return out
end

-- ... and the ones a click would actually fire right now: mouse on AND the
-- insecure blocker stacked above stood down
local function live(b, kind, attr)
    local out = {}
    for _, f in ipairs(targets(b, kind)) do
        local blocked = f.blocker and f.blocker.__mouse
        if f.__mouse and not blocked and f.__attr[attr] then out[#out + 1] = f.__attr[attr] end
    end
    return out
end

test("combat click options default to allowed", function()
    local b = druidBoot()
    assertTrue(b.ns.CombatCastAllowed(), "buffing allowed out of the box")
    assertTrue(b.ns.CombatDismissAllowed(), "dismissing allowed out of the box")
    b.m.state.combat = true
    assertTrue(b.ns.CastAllowedNow(), "and that includes mid-fight")
    assertTrue(b.ns.DismissAllowedNow())
end)

test("opting out gates clicks in combat only", function()
    local b = druidBoot()
    b.ns.db.combatCast = false
    b.ns.db.combatDismiss = false
    assertTrue(b.ns.CastAllowedNow(), "out of combat is never gated")
    assertTrue(b.ns.DismissAllowedNow(), "out of combat is never gated")
    b.m.state.combat = true
    assertFalse(b.ns.CastAllowedNow(), "gated in combat")
    assertFalse(b.ns.DismissAllowedNow(), "gated in combat")
end)

test("click targets never sit inside the icons they cover", function()
    -- the whole point of the layout: a SecureActionButton makes its parent
    -- chain protected, and a protected parent cannot be hidden in combat -
    -- which used to leave icons of buffs you had just been given on screen
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
        m.state.partyNames = { "Tanky" }
    end)
    b.ns.SetTrackAll(b.ns.entries, true)
    b.ns.RefreshTracker()
    local all = {}
    for _, t in ipairs(targets(b, "spell")) do all[#all + 1] = t end
    for _, t in ipairs(targets(b, "macro")) do all[#all + 1] = t end
    assertTrue(#all > 0, "there are targets to check")
    for _, t in ipairs(all) do
        local p = t.__parent
        assertEqual(p and p.__name, "UnbuffedSecureLayer", "target parked in the secure layer")
        assertEqual(p.__parent and p.__parent.__name, "UIParent", "which hangs off UIParent alone")
    end
end)

test("a buff landing mid-fight clears its icon", function()
    -- the regression this layout exists for
    local b = druidBoot()
    track(b, 1126)
    enterCombat(b)
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "missing mid-fight -> one icon")

    b.m.state.buffs = {
        { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 },
    }
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "buffed -> nothing to show")
    local checked = 0
    for _, f in ipairs(b.m.__frames) do
        if f.__parent and f.__parent.__name == "UnbuffedContainer" then
            checked = checked + 1
            assertFalse(f.__shown, "and the icon is gone, combat or not")
        end
    end
    assertTrue(checked > 1, "there were icons to hide")
end)

test("own icon stays armed through a fight, and the option gates it live", function()
    local b = druidBoot()
    track(b, 1126)
    b.ns.RefreshTracker()
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "out of combat: clickable, armed with the missing buff")

    enterCombat(b)
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "in combat: still clickable (the whole point of US-57)")

    b.ns.db.combatCast = false
    b.ns.RefreshTracker()
    assertEqual(#live(b, "spell", "spell"), 0, "opted out mid-fight: switched off at once")
    assertEqual(#armed(b, "spell", "spell"), 1, "the spell itself cannot be cleared in combat")

    leaveCombat(b)
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "opting out never touches out-of-combat clicks")
end)

test("party bar icon casts on its own member, gated the same way", function()
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
        m.state.partyNames = { "Tanky" }
    end)
    track(b, 1126)
    b.ns.RefreshTracker()
    local macros = live(b, "macro", "macrotext")
    assertEqual(#macros, 1, "one clickable party icon")
    assertTrue(macros[1]:find("@party1", 1, true), "hard-targeted at the member")
    assertTrue(macros[1]:find("Mark of the Wild", 1, true), "single-target line")

    enterCombat(b)
    assertEqual(#live(b, "macro", "macrotext"), 1, "still castable in combat")

    b.ns.db.combatCast = false
    b.ns.RefreshTracker()
    assertEqual(#live(b, "macro", "macrotext"), 0, "opted out: switched off")
end)

test("a member's buff dropping mid-fight arms its bar icon", function()
    -- buffing OTHERS runs through the same secure targets as buffing
    -- yourself, so the EnableMouse lockdown bug hit it identically
    local b = druidBoot(function(m)
        m.state.party = { "WARRIOR" }
        m.state.partyNames = { "Tanky" }
    end)
    track(b, 1126)
    -- member fully buffed at the pull: bar target reserved, not live
    b.m.state.unitBuffs.party1 = {
        { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 },
    }
    b.ns.RefreshTracker()
    assertEqual(#live(b, "macro", "macrotext"), 0, "buffed member -> nothing clickable")
    assertEqual(#armed(b, "macro", "macrotext"), 1, "but the reservation is armed")

    enterCombat(b)
    b.m.state.unitBuffs.party1 = {}
    b.m.Fire("UNIT_AURA", "party1")
    local macros = live(b, "macro", "macrotext")
    assertEqual(#macros, 1, "clickable the moment the member loses it")
    assertTrue(macros[1]:find("@party1", 1, true), "and still aimed at the member")
end)

test("asking for an incoming buff keeps working mid-fight, even when blocked", function()
    -- the ask is plain insecure Lua (party chat), so it survived the
    -- EnableMouse lockdown; this pins down BOTH mid-fight routes: through
    -- the live target's PostClick, and through the blocker's forward to
    -- the icon when casting is opted out
    local b = druidBoot(function(m)
        m.state.spellNames[1459] = "Arcane Intellect"
        m.state.party = { "MAGE" }
        m.state.partyNames = { "Sparkles" }
    end)
    track(b, 1459) -- the AI the mage owes me
    b.ns.RefreshTracker()
    enterCombat(b)

    local target
    for _, f in ipairs(targets(b, "spell")) do
        if f.entryKey == 1459 then target = f end
    end
    assertTrue(target ~= nil, "foreign icon has a click target")
    assertTrue(target.__attr.spell == nil, "which casts nothing itself")
    assertTrue(target.__mouse and not target.blocker.__mouse, "and takes clicks")
    target.__scripts.PostClick(target, "LeftButton")
    assertEqual(#b.m.__chat, 1, "click mid-fight -> ask in party chat")
    assertTrue(b.m.__chat[1].msg:find("Arcane Intellect", 1, true), "asks for the right buff")

    -- opting out of combat casting raises the blocker; the ask must
    -- fall through it to the icon regardless
    b.ns.db.combatCast = false
    b.ns.RefreshTracker()
    assertTrue(target.blocker.__mouse, "blocker up")
    b.m.state.now = b.m.state.now + 10 -- past the ask throttle
    target.blocker.__scripts.OnMouseDown(target.blocker, "LeftButton")
    assertEqual(#b.m.__chat, 2, "blocked slot still asks in chat")
end)

test("targets are armed and waiting before the buff goes missing", function()
    -- the fix hinges on this: a secure button can neither be created NOR
    -- re-armed in combat, so every buff that could drop mid-fight needs a
    -- slot of its own, armed while we were still out of combat
    local b = druidBoot()
    b.ns.SetTrackAll(b.ns.entries, true)
    b.m.state.buffs = {
        { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 },
        { name = "Thorns", duration = 600, expirationTime = b.m.state.now + 500 },
        { name = "Omen of Clarity", duration = 1800, expirationTime = b.m.state.now + 1700 },
    }
    b.ns.RefreshTracker()
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "fully buffed -> no icons")
    assertEqual(#armed(b, "spell", "spell"), 3, "all three reserved and armed anyway")
    assertEqual(#live(b, "spell", "spell"), 0, "but nothing is clickable yet")

    -- MotW drops mid-fight: the waiting target picks up the clicks (its
    -- mouse was switched on when the fight began; only its blocker moves)
    enterCombat(b)
    b.m.state.buffs = { b.m.state.buffs[2], b.m.state.buffs[3] }
    b.ns.RefreshTracker()
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "clickable the moment it goes missing")
end)

test("mid-fight toggling never wedges or casts from an empty slot", function()
    -- the 2026-08 live bug: EnableMouse became protected in combat, so the
    -- in-combat toggle both errored (ADDON_ACTION_BLOCKED) and left t.active
    -- out of sync - the icon stayed click-dead even after the fight
    local b = druidBoot()
    track(b, 1126)
    b.ns.RefreshTracker()
    enterCombat(b)
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild", "missing at the pull")

    -- granted mid-fight: the armed target must stop taking clicks at once
    b.m.state.buffs = {
        { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 },
    }
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(#live(b, "spell", "spell"), 0, "buffed mid-fight -> click-dead")

    -- and dropping again in the SAME fight re-arms it
    b.m.state.buffs = {}
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "dropped again -> clickable again")

    leaveCombat(b)
    assertEqual(table.concat(live(b, "spell", "spell")), "Mark of the Wild",
        "and still clickable after the fight (the wedge regression)")
end)

test("a fight freezes slots, so an icon never drifts off its target", function()
    local b = druidBoot()
    b.ns.SetTrackAll(b.ns.entries, true)
    b.ns.RefreshTracker()
    local plan = b.ns.slotPlan
    local thorns = plan[467]
    assertTrue(thorns and thorns > 1, "Thorns sits behind Mark of the Wild")

    -- MotW comes in mid-fight: out of combat Thorns would slide forward,
    -- in combat it has to stay put - its click target cannot follow it
    enterCombat(b)
    b.m.state.buffs = {
        { name = "Mark of the Wild", duration = 1800, expirationTime = b.m.state.now + 1700 },
    }
    b.ns.RefreshTracker()
    assertEqual(b.ns.slotPlan[467], thorns, "slot assignment frozen for the fight")

    leaveCombat(b)
    assertTrue(b.ns.slotPlan[467] < thorns, "and it compacts again once the fight ends")
end)
