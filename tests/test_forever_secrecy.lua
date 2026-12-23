-- WoW Forever live build (1.60.1.71037): aura secrecy is decided PER AURA,
-- range answers are secret, and aura instance ids stay readable mid-fight.
-- Live report 2026-11-22 (paladin): Righteous Fury shown "missing" right
-- after a recast, and NOT shown after it had dropped; other buffs hit or
-- miss; "Unbuffed error" lines in chat while grouped.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local NAMES = {
    [25780] = "Righteous Fury", [465] = "Devotion Aura", [19740] = "Blessing of Might",
    [1459] = "Arcane Intellect", [1126] = "Mark of the Wild",
}

local function paladin(setup)
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "PALADIN"
        m.state.spellNames = NAMES
        m.state.spellbook = { "Righteous Fury", "Devotion Aura", "Blessing of Might" }
        if setup then setup(m) end
    end)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.SetTrackAll(b.ns.foreignEntries, false)
    b.ns.GetEntryConfig(25780).track = true
    return b
end

local function fury(b)
    for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
        if v.entry.key == 25780 then return v end
    end
    return nil
end

local function rf(m, left)
    return { name = "Righteous Fury", duration = 1800, expirationTime = m.state.now + (left or 1800) }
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

------------------------------------------------------------------------
-- out of combat: one always-secret buff must not poison the scan
------------------------------------------------------------------------

test("secrecy: an always-secret buff next to Righteous Fury - the live report", function()
    local b = paladin(function(m)
        -- the always-secret aura comes back as a table of SECRET VALUES,
        -- which is what made the old whole-list read throw
        m.state.buffs = { { name = "Hidden Thing", alwaysSecret = true, secretFields = true }, rf(m) }
    end)
    assertEqual(fury(b), nil, "Righteous Fury up -> quiet")
    assertFalse(b.ns.aurasFrozen, "out of combat nothing is frozen")

    -- it drops (or is cancelled): seen at once, not hidden by a stale snapshot
    b.m.state.buffs = { b.m.state.buffs[1] }
    assertEqual(fury(b) and fury(b).state, "missing", "dropped -> missing at once")

    -- recast: seen at once, no stale "missing"
    b.m.state.buffs[2] = rf(b.m)
    assertEqual(fury(b), nil, "recast -> quiet at once")
end)

test("secrecy: the old whole-list read really died on such a buff (mock check)", function()
    local b = paladin(function(m)
        m.state.buffs = { { name = "Hidden Thing", alwaysSecret = true, secretFields = true }, rf(m) }
    end)
    local aura = b.m.C_UnitAuras.GetBuffDataByIndex("player", 1)
    local ok = pcall(function() return aura.expirationTime > 0 end)
    assertFalse(ok, "comparing the secret expiry throws, as on the live client")
end)

test("secrecy: the index walk (no instance-id API) skips a secret buff too", function()
    local b = paladin(function(m)
        m.state.buffs = { { name = "Hidden Thing", alwaysSecret = true }, rf(m) }
    end)
    b.m.C_UnitAuras.GetUnitAuraInstanceIDs = nil
    assertEqual(fury(b), nil, "Righteous Fury still read")
    b.m.state.buffs = { b.m.state.buffs[1] }
    assertEqual(fury(b) and fury(b).state, "missing", "and its loss seen")
end)

------------------------------------------------------------------------
-- in combat: readable instance ids reveal a buff that ENDED early
------------------------------------------------------------------------

test("secrecy: Righteous Fury cancelled mid-fight shows up at once", function()
    local b = paladin(function(m) m.state.buffs = { rf(m) } end)
    assertEqual(fury(b), nil, "up before the pull")
    enterCombat(b)
    assertEqual(fury(b), nil, "still up, unreadable")
    assertTrue(b.ns.aurasFrozen, "frozen hint shown")
    b.m.state.buffs = {} -- right-click cancel / dispel
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(fury(b) and fury(b).state, "missing", "its instance vanished -> missing")
    -- recast mid-fight: the aura lands (unreadable), then the cast event
    b.m.state.buffs = { rf(b.m) }
    b.m.Fire("UNIT_AURA", "player")
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 25780)
    assertEqual(fury(b), nil, "recast -> quiet again")
    leaveCombat(b)
    assertEqual(fury(b), nil, "and still quiet once readable")
end)

test("secrecy: a refresh keeps the instance, so a later cancel is still caught", function()
    local b = paladin(function(m) m.state.buffs = { rf(m, 100) } end)
    b.ns.GetEntryConfig(25780).warn = 180
    assertEqual(fury(b).state, "expiring", "100 s left")
    enterCombat(b)
    -- refresh on top of the running buff: same aura instance on the client
    b.m.state.buffs[1].expirationTime = b.m.state.now + 1800
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 25780)
    assertEqual(fury(b), nil, "refreshed -> quiet")
    b.m.state.buffs = {}
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(fury(b) and fury(b).state, "missing", "cancel after the refresh still seen")
end)

test("live 2026-12-14: Kings right-clicked off in combat while auras stay readable", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "PALADIN"
        m.state.spellNames = {
            [25780] = "Righteous Fury", [20217] = "Blessing of Kings", [19740] = "Blessing of Might",
            [19742] = "Blessing of Wisdom", [20154] = "Seal of Righteousness", [1311649] = "Seal of Fury",
            [7294] = "Retribution Aura", [465] = "Devotion Aura",
        }
        m.state.spellbook = { "Righteous Fury", "Blessing of Kings", "Blessing of Might", "Blessing of Wisdom",
            "Seal of Righteousness", "Seal of Fury", "Devotion Aura", "Retribution Aura" }
        local now = m.state.now
        m.state.buffs = {
            { name = "Righteous Fury", duration = 1800, expirationTime = now + 260, source = "player" },
            { name = "Retribution Aura", duration = 0, expirationTime = 0, source = "player" },
            { name = "Blessing of Kings", duration = 3600, expirationTime = now + 3536, source = "player" },
            { name = "Seal of Fury", duration = 30, expirationTime = now + 15, source = "player", spellId = 20422 },
            { name = "Warchief's Blessing", duration = 3600, expirationTime = now + 1503 },
        }
    end)
    -- the user's saved paladin settings
    local db = b.ns.ClassDB()
    db.poolPrio = { blessing = { 20217, 19740, 19742 } }
    b.ns.GetEntryConfig(19740).track = false
    b.ns.GetEntryConfig(19742).track = false
    b.ns.GetEntryConfig(20217).noCity = true
    local function kings()
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 20217 then return v end
        end
    end
    assertEqual(kings(), nil, "kings up")
    enterCombat(b)
    b.m.state.aurasSecret = false -- what adebug showed live
    table.remove(b.m.state.buffs, 3)
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(kings() and kings().state, "missing", "kings gone -> missing icon")
end)

test("secrecy: secret id list, but UNIT_AURA names the removed instance -> missing at once", function()
    local b = T.boot(function(m)
        m.UseForeverAPI()
        m.state.class = "PALADIN"
        m.state.spellNames = { [20217] = "Blessing of Kings", [25780] = "Righteous Fury" }
        m.state.spellbook = { "Blessing of Kings", "Righteous Fury" }
        m.state.instanceIDsSecret = true
        m.state.buffs = {
            { name = "Blessing of Kings", duration = 3600, expirationTime = m.state.now + 3000, source = "player" },
            rf(m),
        }
    end)
    b.ns.SetTrackAll(b.ns.entries, false)
    b.ns.GetEntryConfig(20217).track = true
    local function kings()
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 20217 then return v end
        end
    end
    assertEqual(kings(), nil, "kings up before the pull")
    local kingsID = b.m.state.buffs[1].auraInstanceID
    assertTrue(kingsID ~= nil, "instance id assigned by the scan")
    enterCombat(b)

    -- right-click cancel: the plain event alone cannot tell (frozen)
    table.remove(b.m.state.buffs, 1)
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(kings(), nil, "no removal info -> frozen, as before")

    -- a SECRET removal list is ignored without touching it
    b.m.Fire("UNIT_AURA", "player", { removedAuraInstanceIDs = b.m.SECRET })
    assertEqual(kings(), nil, "secret removal list: still frozen")

    -- the event names the removed instance -> gone at once
    b.m.Fire("UNIT_AURA", "player", { removedAuraInstanceIDs = { kingsID } })
    assertEqual(kings() and kings().state, "missing", "removed id -> kings missing")

    -- the other buff is untouched
    assertEqual(fury(b), nil, "righteous fury still counted as up")
end)

test("secrecy: a buff that stays readable in combat (never secret) is live", function()
    local b = paladin()
    enterCombat(b)
    assertEqual(fury(b) and fury(b).state, "missing", "pulled without it")
    b.m.state.buffs = { { name = "Righteous Fury", duration = 1800,
        expirationTime = b.m.state.now + 1800, neverSecret = true } }
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(fury(b), nil, "readable mid-fight -> quiet without any cast event")
end)

test("secrecy: replaced by an unreadable instance in the same scan = kept (rebuff by someone)", function()
    local b = paladin(function(m)
        m.state.party = { "PALADIN" }
        m.state.buffs = { { name = "Blessing of Might", duration = 3600, expirationTime = m.state.now + 600 } }
    end)
    b.ns.GetEntryConfig(25780).track = false
    b.ns.GetEntryConfig(19740).track = true
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "blessed")
    enterCombat(b)
    -- the other paladin re-blesses: old instance out, new one in, one update
    b.m.state.buffs = { { name = "Blessing of Might", duration = 3600, expirationTime = b.m.state.now + 3600 } }
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "not shown as missing")
end)

test("secrecy: secret instance ids fall back to the frozen snapshot", function()
    local b = paladin(function(m)
        m.state.instanceIDsSecret = true
        m.state.buffs = { rf(m) }
    end)
    assertEqual(fury(b), nil, "up before the pull")
    enterCombat(b)
    b.m.state.buffs = {}
    b.m.Fire("UNIT_AURA", "player")
    assertEqual(fury(b), nil, "cannot know mid-fight: frozen, as before")
    leaveCombat(b)
    assertEqual(fury(b) and fury(b).state, "missing", "corrected once readable")
end)

test("secrecy: a readable name with a secret timer borrows the remembered expiry", function()
    local b = paladin(function(m) m.state.buffs = { rf(m, 100) } end)
    b.ns.GetEntryConfig(25780).warn = 30
    assertEqual(fury(b), nil, "100 s left, warn at 30")
    b.m.state.buffs[1].timingSecret = true
    b.m.state.now = b.m.state.now + 80
    local v = fury(b)
    assertEqual(v and v.state, "expiring", "remembered expiry keeps counting")
    assertEqual(math.floor(v.remaining + 0.5), 20, "20 s left")
end)

------------------------------------------------------------------------
-- range: UnitInRange only answers with secrets on Forever
------------------------------------------------------------------------

test("secrecy: a secret UnitInRange never throws; distance decides instead", function()
    local b = paladin(function(m)
        m.state.party = { "MAGE" }
    end)
    b.ns.GetEntryConfig(25780).track = false
    b.ns.GetEntryConfig(1459).track = true
    b.ns.GetEntryConfig(1459).where = "range"
    local okA, vis = pcall(b.ns.ComputeVisible, b.m.state.now)
    assertTrue(okA, "no error: " .. tostring(vis))
    assertEqual(#vis, 1, "mage at 10 yd -> nag")
    b.m.state.unitDistSq = { party1 = 60 * 60 }
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 0, "mage at 60 yd -> quiet")
    b.m.UnitDistanceSquared = nil
    assertEqual(#b.ns.ComputeVisible(b.m.state.now), 1, "no answer at all -> fail open")
end)

-- live report 2026-11-26: far members still nagged in the open world -
-- UnitDistanceSquared gave no answer and the gate failed open
test("range: no distance answer -> position, map and visibility decide", function()
    local b = paladin(function(m)
        m.state.party = { "MAGE", "WARRIOR" }
    end)
    b.ns.GetEntryConfig(25780).track = false
    b.ns.GetEntryConfig(1459).track = true
    b.ns.GetEntryConfig(1459).where = "range"
    b.ns.GetEntryConfig(19740).track = true
    b.ns.GetEntryConfig(19740).where = "range"
    b.m.UnitDistanceSquared = function() return 0, false end
    -- Arcane Intellect only (Might is also missing on the paladin's own icons)
    local function nag()
        local n = 0
        for _, v in ipairs(b.ns.ComputeVisible(b.m.state.now)) do
            if v.entry.key == 1459 then n = n + 1 end
        end
        return n
    end
    local function bar() return b.ns.ComputeGroupVisible(b.m.state.now)[2] end

    b.m.state.unitYards = { party1 = 60, party2 = 60 }
    assertEqual(nag(), 0, "UnitPosition: mage at 60 yd -> quiet")
    assertEqual(#bar().list, 0, "UnitPosition: warrior at 60 yd -> empty bar")
    b.m.state.unitYards = { party1 = 15, party2 = 15 }
    assertEqual(nag(), 1, "UnitPosition: mage at 15 yd -> nag")
    assertEqual(#bar().list, 1, "UnitPosition: warrior at 15 yd -> Might missing")

    b.m.state.unitYards = nil
    b.m.state.unitMapYards = { party1 = 80 }
    assertEqual(nag(), 0, "map position: mage at 80 yd -> quiet")
    b.m.state.unitMapYards = { party1 = 30 }
    assertEqual(nag(), 1, "map position: mage at 30 yd -> nag")

    b.m.state.unitMapYards = nil
    b.m.state.unitFar = { party1 = true }
    assertEqual(nag(), 0, "out of sight -> quiet even with no distance at all")
    local near, source = b.ns.api.UnitRange("party1")
    assertEqual(near, false)
    assertEqual(source, "not visible")

    b.m.state.unitFar = {}
    assertEqual(nag(), 1, "nothing answers at all -> still fail open")
end)

test("secrecy: group bars with secret range answers still build", function()
    local b = paladin(function(m)
        m.state.party = { "WARRIOR" }
    end)
    b.ns.GetEntryConfig(25780).track = false
    b.ns.GetEntryConfig(19740).track = true
    local ok, members = pcall(b.ns.ComputeGroupVisible, b.m.state.now)
    assertTrue(ok, "no error: " .. tostring(members))
    assertEqual(#members[1].list, 1, "warrior missing Might")
end)

------------------------------------------------------------------------
-- error log
------------------------------------------------------------------------

test("errors: Safecall keeps each distinct error once, with a count", function()
    local b = paladin()
    b.ns.Safecall(function() error("boom A", 0) end)
    b.ns.Safecall(function() error("boom A", 0) end)
    b.ns.Safecall(function(x) error("boom " .. x, 0) end, "B")
    local log = b.env.UnbuffedDB.errorLog
    assertEqual(#log, 2, "two distinct errors")
    assertEqual(log[1].msg, "boom A")
    assertEqual(log[1].count, 2, "repeat counted, not duplicated")
    assertEqual(log[2].msg, "boom B", "arguments still reach the function")
    assertTrue(b.ns.Safecall(function(x) assert(x == 7) end, 7), "success returns true")
    b.m.SlashCmdList["UNBUFFED"]("errors clear")
    assertEqual(b.env.UnbuffedDB.errorLog, nil, "cleared")
end)

test("debug: /unbuffed adebug for the player and a party member runs clean", function()
    local b = paladin(function(m)
        m.state.party = { "WARRIOR" }
        m.state.buffs = { rf(m) }
    end)
    b.ns.GetEntryConfig(20217).track = true
    local printed = {}
    b.m.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    b.m.SlashCmdList["UNBUFFED"]("adebug")
    b.m.SlashCmdList["UNBUFFED"]("adebug party1")
    b.m.SlashCmdList["UNBUFFED"]("adebug party3")
    assertEqual(b.env.UnbuffedDB.errorLog, nil, "no error logged")
    -- the report goes to the SavedVariables log, the chat gets one line each
    local chat = table.concat(printed, " | ")
    assertEqual(#printed, 3, "one chat line per call")
    assertTrue(chat:find("party3 does not exist", 1, true), "missing member reported in chat")
    local all = table.concat(b.env.UnbuffedDB.debugLog or {}, " | ")
    assertTrue(all:find("aura scan party1", 1, true), "party scan logged")
    assertTrue(all:find("UnitInRange SECRET", 1, true), "secret range reported")
    assertTrue(all:find("own: Righteous Fury - ok", 1, true), "own buff gates logged")
    assertTrue(all:find("display: container", 1, true), "display state logged")
    assertFalse(chat:find("aura scan", 1, true), "no report in the chat")

    -- /unbuffed log clear empties it
    b.m.SlashCmdList["UNBUFFED"]("log clear")
    assertEqual(b.env.UnbuffedDB.debugLog, nil, "log cleared")
end)

test("debug: cdebug logs buff casts only, never attacks or procs", function()
    local b = paladin()
    b.ns.db.castDebug = true
    local printed = {}
    b.m.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    enterCombat(b)
    b.m.state.aurasSecret = false
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g1", 999999)  -- proc / not in my book
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g2", 25780)   -- Righteous Fury
    b.m.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "g3", 25780)   -- the same again
    assertEqual(#printed, 0, "nothing in the chat")
    local log = b.env.UnbuffedDB.debugLog or {}
    assertEqual(#log, 1, "one line: the buff cast, repeats folded")
    assertTrue(log[1]:find("Righteous Fury", 1, true) and log[1]:find("[combat]", 1, true), "buff cast, tagged combat")
end)
