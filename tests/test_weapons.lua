-- US-54 weapon temp enchants: shaman imbues and rogue poisons - entries
-- exist per EQUIPPED weapon slot, state comes from GetWeaponEnchantInfo
-- (not the aura list), the preferred member is a per-slot mutex choice.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local AXE, DAGGER, SHIELD = 90001, 90002, 90003

-- raw boots (no tracking reset): the mutexDefault member's default-on
-- behavior is part of what these tests pin down
local function shamanBoot(setup)
    return T.boot(function(m)
        m.state.class = "SHAMAN"
        m.state.spellNames = {
            [8017] = "Rockbiter Weapon", [8024] = "Flametongue Weapon",
            [8033] = "Frostbrand Weapon", [8232] = "Windfury Weapon",
        }
        m.state.spellbook = {
            "Rockbiter Weapon", "Flametongue Weapon", "Frostbrand Weapon", "Windfury Weapon",
        }
        m.state.inventory = { [16] = AXE }
        m.state.items = {
            [AXE] = { name = "Test Axe", equipLoc = "INVTYPE_WEAPON" },
            [SHIELD] = { name = "Test Shield", equipLoc = "INVTYPE_SHIELD" },
        }
        if setup then setup(m) end
    end)
end

-- knows the craft spells for Instant, Deadly and Crippling (not the rest)
local function rogueBoot(setup)
    return T.boot(function(m)
        m.state.class = "ROGUE"
        m.state.spellNames = {
            [8681] = "Instant Poison", [2835] = "Deadly Poison",
            [3420] = "Crippling Poison", [5763] = "Mind-numbing Poison",
            [13220] = "Wound Poison",
        }
        m.state.spellbook = { "Instant Poison", "Deadly Poison", "Crippling Poison" }
        m.state.inventory = { [16] = AXE, [17] = DAGGER }
        m.state.items = {
            [AXE] = { name = "Test Axe", equipLoc = "INVTYPE_WEAPON" },
            [DAGGER] = { name = "Test Dagger", equipLoc = "INVTYPE_WEAPONOFFHAND" },
            [SHIELD] = { name = "Test Shield", equipLoc = "INVTYPE_SHIELD" },
        }
        if setup then setup(m) end
    end)
end

local function keys(b)
    local set = {}
    for _, e in ipairs(b.ns.entries) do set[e.key] = e end
    return set
end

-- the secure click target armed for one entry (targets carry __attr.type,
-- plain icon frames never touch attributes)
local function targetFor(b, key)
    for _, f in ipairs(b.m.__frames) do
        if f.__attr and f.__attr.type and f.entryKey == key then return f end
    end
    return nil
end

test("shaman: one entry per known imbue, main hand only", function()
    local b = shamanBoot()
    assertEqual(#b.ns.entries, 4, "four imbues known -> four MH entries")
    local k = keys(b)
    assertTrue(k["mh:8017"] ~= nil, "Rockbiter MH entry")
    assertTrue(k["mh:8232"] ~= nil, "Windfury MH entry")
    assertTrue(k["oh:8017"] == nil, "no OH entry without an OH weapon")
    assertEqual(k["mh:8017"].mutex, "imbue:mh", "per-slot mutex string")

    -- no weapon equipped at all -> nothing to imbue, no entries
    local b2 = shamanBoot(function(m) m.state.inventory = {} end)
    assertEqual(#b2.ns.entries, 0, "bare-handed -> no imbue entries")
end)

test("shaman: MH imbue missing / satisfied / expiring", function()
    local b = shamanBoot()
    -- Rockbiter is the mutexDefault -> tracked out of the box, the other
    -- three imbues stay an explicit choice
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "exactly one imbue nag out of the box")
    assertEqual(vis[1].state, "missing")
    assertEqual(vis[1].spellID, 8017, "and it suggests Rockbiter")

    -- ANY temp enchant on the slot satisfies the entry
    b.m.state.weaponEnchants.mh = { remainingMs = 200000 }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "enchant up -> quiet")

    -- real remaining time from GetWeaponEnchantInfo drives the warning
    -- (default warn for a 5 min imbue = 30 s)
    b.m.state.weaponEnchants.mh = { remainingMs = 20000 }
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "expiring", "20 s left < 30 s warn")
    assertEqual(math.floor(vis[1].remaining), 20, "remaining seconds from the API")
end)

test("shaman: preferred imbue drives icon and armed cast", function()
    local b = shamanBoot()
    -- the user prefers Windfury: untick Rockbiter, tick Windfury
    b.ns.GetEntryConfig("mh:8017").track = false
    b.ns.GetEntryConfig("mh:8232").track = true
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].spellID, 8232, "missing icon is the preferred imbue")
    assertEqual(vis[1].icon, "tex:8232", "icon follows the preference")

    b.ns.RefreshTracker()
    local t = targetFor(b, "mh:8232")
    assertTrue(t ~= nil, "secure target armed for the preference")
    assertEqual(t.__attr.type, "spell", "imbues cast like any spell")
    assertEqual(t.__attr.spell, "Windfury Weapon", "click casts the preferred imbue")

    -- stale double-track: the mutex guard still shows only ONE imbue
    b.ns.GetEntryConfig("mh:8017").track = nil -- back to default-on
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1, "mutex: one imbue nag per slot, ever")
end)

test("rogue: poisons untrained -> no entries at all", function()
    local b = rogueBoot(function(m) m.state.spellbook = {} end)
    assertEqual(#b.ns.entries, 0, "no craft spells known -> nothing tracked")
end)

test("rogue: dual wield gets MH+OH entries, gated per craft spell", function()
    local b = rogueBoot()
    assertEqual(#b.ns.entries, 6, "3 known poisons x 2 weapon slots")
    local k = keys(b)
    assertTrue(k["mh:8681"] ~= nil and k["oh:8681"] ~= nil, "Instant on both slots")
    assertTrue(k["mh:13220"] == nil, "untrained Wound Poison has no entry")
    assertEqual(k["oh:8681"].mutex, "poison:oh", "slots are independent choices")

    -- Instant Poison is each slot's default -> two missing nags
    local vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 2, "one nag per unbuffed weapon")
    assertEqual(vis[1].entry.key, "mh:8681")
    assertEqual(vis[2].entry.key, "oh:8681")

    -- per-slot state: poison up on the MH leaves only the OH nag
    b.m.state.weaponEnchants.mh = { remainingMs = 1500000 }
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(#vis, 1)
    assertEqual(vis[1].entry.key, "oh:8681", "slots evaluate independently")

    -- and the 30 min poison warns at the 180 s default
    b.m.state.weaponEnchants.oh = { remainingMs = 100000 }
    vis = b.ns.ComputeVisible(b.m.state.now)
    assertEqual(vis[1] and vis[1].state, "expiring", "100 s left < 180 s warn")
end)

test("rogue: no OH entries for a shield or an empty slot 17", function()
    local b = rogueBoot(function(m) m.state.inventory[17] = SHIELD end)
    assertEqual(#b.ns.entries, 3, "shield: MH entries only")
    assertTrue(keys(b)["oh:8681"] == nil, "a shield takes no poison")

    local b2 = rogueBoot(function(m) m.state.inventory[17] = nil end)
    assertEqual(#b2.ns.entries, 3, "empty slot 17: MH entries only")
end)

test("rogue: equipment swap rebuilds the slot entries", function()
    local b = rogueBoot(function(m) m.state.inventory[17] = nil end)
    assertEqual(#b.ns.entries, 3, "MH only before the swap")
    b.m.state.inventory[17] = DAGGER
    b.m.Fire("PLAYER_EQUIPMENT_CHANGED", 17, false)
    assertEqual(#b.ns.entries, 6, "equipping an OH weapon adds its entries")
    b.m.state.inventory[17] = SHIELD
    b.m.Fire("UNIT_INVENTORY_CHANGED", "player")
    assertEqual(#b.ns.entries, 3, "swapping to a shield removes them again")
end)

test("rogue: click macro uses the best carried rank on the right slot", function()
    local b = rogueBoot(function(m)
        m.state.bags = { 6947, 6950 } -- Instant Poison ranks I and III
    end)
    b.ns.RefreshTracker()
    local mh, oh = targetFor(b, "mh:8681"), targetFor(b, "oh:8681")
    assertTrue(mh ~= nil and oh ~= nil, "both slots have armed targets")
    assertEqual(mh.__attr.type, "macro", "poisons apply via macro, not spell")
    assertEqual(mh.__attr.macrotext, "/use item:6950\n/use 16", "highest rank, MH slot")
    assertEqual(oh.__attr.macrotext, "/use item:6950\n/use 17", "same poison, OH slot")

    -- no poison in the bags -> nothing armed, the click falls through
    b.m.state.bags = {}
    b.ns.RefreshTracker()
    assertTrue(mh.__attr.macrotext == nil, "no carried poison -> no macro")
    assertEqual(mh.__attr.type, "spell", "and the target casts nothing")
end)
