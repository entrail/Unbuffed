-- Profiles: account-wide config by default, per-character opt-in copies,
-- legacy-save migration and copy-from-another-character.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

-- seed a pre-boot SavedVariables table (setup runs before the files load,
-- so writes to m.__env.UnbuffedDB are what ADDON_LOADED finds on disk)
local function bootWithDB(db, setup)
    return T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = { [1126] = "Mark of the Wild" }
        m.state.spellbook = { "Mark of the Wild" }
        m.__env.UnbuffedDB = db
        if setup then setup(m) end
    end)
end

test("profiles: legacy save moves into .global unchanged", function()
    local b = bootWithDB({
        askMessage = "custom ask",
        container = { size = 55 },
        classes = { DRUID = { buffs = { [1126] = { track = true } } } },
    })
    local db = b.env.UnbuffedDB
    assertEqual(db.profileVersion, 1, "restructured")
    assertEqual(db.global.askMessage, "custom ask", "legacy key moved down")
    assertEqual(db.global.container.size, 55, "legacy container kept")
    assertTrue(b.ns.db == db.global, "active profile = account-wide")
    assertEqual(b.ns.GetEntryConfig(1126).track, true, "class config survived")
    assertEqual(db.global.askMessageExpiring, b.ns.DEFAULT_ASK_EXPIRING,
        "new defaults filled in")
end)

test("profiles: fresh install starts account-wide", function()
    local b = bootWithDB(nil)
    assertTrue(b.ns.db == b.env.UnbuffedDB.global, "global active")
    assertFalse(b.ns.CharProfileActive(), "no char profile")
    assertEqual(b.ns.charKey, "Me - Realm", "char key = name - realm")
end)

test("profiles: enabling seeds a copy, changes stay separate", function()
    local b = bootWithDB(nil)
    b.ns.db.container.size = 50
    b.ns.SetCharProfile(true)
    assertTrue(b.ns.CharProfileActive(), "char profile active")
    assertTrue(b.ns.db ~= b.env.UnbuffedDB.global, "own table now")
    assertEqual(b.ns.db.container.size, 50, "seeded from what was active")

    b.ns.db.container.size = 22
    assertEqual(b.env.UnbuffedDB.global.container.size, 50, "global untouched")

    -- back to account-wide: the copy is kept and returns on re-enable
    b.ns.SetCharProfile(false)
    assertTrue(b.ns.db == b.env.UnbuffedDB.global, "global again")
    assertFalse(b.ns.CharProfileActive())
    b.ns.SetCharProfile(true)
    assertEqual(b.ns.db.container.size, 22, "kept copy came back")
end)

test("profiles: an enabled char profile is picked at boot", function()
    local b = bootWithDB({
        profileVersion = 1,
        global = { container = { size = 40 } },
        chars = {
            ["Me - Realm"] = { enabled = true, profile = { container = { size = 33 } } },
        },
    })
    assertTrue(b.ns.CharProfileActive(), "char profile active from boot")
    assertEqual(b.ns.db.container.size, 33, "char profile values win")
    assertEqual(b.ns.db.askMessage, b.ns.DEFAULT_ASK, "defaults filled into it")
end)

test("profiles: list shows other chars only, sorted", function()
    local b = bootWithDB({
        profileVersion = 1,
        global = {},
        chars = {
            ["Zed - Realm"] = { profile = {} },
            ["Me - Realm"] = { enabled = true, profile = {} },
            ["Alt - Realm"] = { profile = {} },
            ["NoProfile - Realm"] = { enabled = false }, -- no saved copy
        },
    })
    local list = b.ns.CharProfileList()
    assertEqual(#list, 2, "self and profile-less entries excluded")
    assertEqual(list[1], "Alt - Realm")
    assertEqual(list[2], "Zed - Realm")
end)

test("profiles: copy-from overwrites with a DEEP copy", function()
    local b = bootWithDB({
        profileVersion = 1,
        global = { container = { size = 40 } },
        chars = {
            ["Alt - Realm"] = { profile = { container = { size = 77 }, askMessage = "alt ask" } },
        },
    })
    -- inactive char profile: copy is refused (nothing to overwrite)
    b.ns.CopyProfileFrom("Alt - Realm")
    assertEqual(b.ns.db.container.size, 40, "no-op while account-wide")

    b.ns.SetCharProfile(true)
    b.ns.CopyProfileFrom("Alt - Realm")
    assertEqual(b.ns.db.container.size, 77, "alt values copied")
    assertEqual(b.ns.db.askMessage, "alt ask")
    b.ns.db.container.size = 10
    assertEqual(b.env.UnbuffedDB.chars["Alt - Realm"].profile.container.size, 77,
        "deep copy: source unharmed")

    -- copy from the account-wide config (source key nil)
    b.ns.CopyProfileFrom(nil)
    assertEqual(b.ns.db.container.size, 40, "account-wide values copied")
    assertTrue(b.ns.db ~= b.env.UnbuffedDB.global, "still the char's own table")
end)

test("window: builds, shows and re-syncs across a profile switch", function()
    -- Safecall surfaces errors via print; turning print into a hard error
    -- makes any swallowed BuildWindow/OnShow failure fail the test
    local b = bootWithDB(nil, function(m)
        m.print = function(msg) error(tostring(msg), 0) end
    end)
    b.m.SlashCmdList["UNBUFFED"]("") -- ToggleWindow -> BuildWindow + Show
    local w = b.m.UnbuffedFrame
    assertTrue(w ~= nil, "window frame created")
    assertTrue(w.__shown, "window shown")
    w.__scripts.OnShow(w) -- the mock's Show() does not fire scripts

    b.ns.SetCharProfile(true) -- repoints ns.db under the open window
    w.__scripts.OnShow(w)     -- re-sync must read the new profile cleanly
    assertTrue(b.ns.CharProfileActive())
    w.__scripts.OnHide(w)
end)
