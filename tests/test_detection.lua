-- Flavor detection (ns.isForever) pinned against drift of the client's
-- project constants. Build 1.60.1.70170 moved WoW Forever from
-- WOW_PROJECT_ID == WOW_PROJECT_MAINLINE (1) to WOW_PROJECT_CAMELOT (18),
-- which silently turned the addon into its Era variant (Era data tier, no
-- cast events, clickable AnyUp-only icons). The Interface number
-- (select(4, GetBuildInfo()) = 16001) decides now.
local T = UB_TEST
local test, assertEqual, assertTrue, assertFalse = T.test, T.assertEqual, T.assertTrue, T.assertFalse

local function registered(b, event)
    for _, f in ipairs(b.m.__frames) do
        if f.__events[event] then return true end
    end
    return false
end

-- GetBuildInfo with all six returns of the live client: version, build,
-- date, Interface number, localized version, build type. The version
-- string follows the Interface number (16001 -> "1.60.1").
local function buildInfo(interface, build)
    local version = string.format("%d.%d.%d", math.floor(interface / 10000),
        math.floor(interface / 100) % 100, interface % 100)
    return function()
        return version, build or "70205", "Oct 2 2026", interface, "Version " .. version, "Release"
    end
end

-- Forever druid; project(m) reshapes the project constants afterwards
local function foreverBoot(project)
    return T.boot(function(m)
        m.UseForeverAPI()
        if project then project(m) end
        m.state.class = "DRUID"
        m.state.spellNames = { [1126] = "Mark of the Wild" }
        m.state.spellbook = { "Mark of the Wild" }
    end)
end

-- the main behaviours that hang off the flag (its aura read-error split in
-- ns.ScanUnitAuras is pinned in test_forever.lua)
local function assertForeverBehaviour(b, label)
    assertTrue(b.ns.isForever, label .. ": isForever")
    assertEqual(b.ns.entryByKey[1126].dur, 3600, label .. ": Forever data tier (60 min MotW)")
    assertTrue(registered(b, "UNIT_SPELLCAST_SUCCEEDED"), label .. ": own casts tracked mid-fight")
    assertTrue(registered(b, "UNIT_SPELLCAST_SENT"), label .. ": cast targets tracked mid-fight")
    assertFalse(b.ns.ClicksEnabled(), label .. ": display only by default")
end

test("detection: the live Forever client (WOW_PROJECT_ID = WOW_PROJECT_CAMELOT = 18) is Forever", function()
    local b = foreverBoot()
    assertEqual(b.m.WOW_PROJECT_ID, 18, "mock sanity: 70170+ shape")
    assertForeverBehaviour(b, "70205")
    assertFalse(b.ns.isTBC, "not TBC")
    local out = {}
    b.env.print = function(s) out[#out + 1] = s end
    b.env.SlashCmdList.UNBUFFED("debug")
    local line
    for _, s in ipairs(out) do if s:find("client=", 1, true) then line = s end end
    assertTrue(line and line:find("client=Forever", 1, true), "debug names the flavor: " .. tostring(line))
end)

test("detection: Forever builds up to 70124 (WOW_PROJECT_ID == MAINLINE, no CAMELOT) stay Forever", function()
    local b = foreverBoot(function(m)
        m.WOW_PROJECT_ID, m.WOW_PROJECT_CAMELOT = 1, nil
    end)
    assertForeverBehaviour(b, "legacy")
    assertFalse(b.ns.isTBC, "not TBC")
end)

test("detection: the Interface band decides, whatever WOW_PROJECT_ID says", function()
    for _, id in ipairs({ 1, 2, 18, 99, false }) do
        for _, withConstants in ipairs({ true, false }) do
            local label = "id=" .. tostring(id) .. " constants=" .. tostring(withConstants)
            local b = foreverBoot(function(m)
                m.WOW_PROJECT_ID = id or nil
                if not withConstants then
                    m.WOW_PROJECT_MAINLINE, m.WOW_PROJECT_CLASSIC, m.WOW_PROJECT_CAMELOT = nil, nil, nil
                end
            end)
            assertForeverBehaviour(b, label)
        end
    end
end)

test("detection: the project id alone still counts if the Interface number leaves the band", function()
    local b = foreverBoot(function(m)
        m.GetBuildInfo = buildInfo(20000, "71000")
    end)
    assertForeverBehaviour(b, "Interface 20000, ID 18")
end)

test("detection: Era (115xx), TBC Anniversary (205xx) and Retail (12xxxx) are never Forever", function()
    local era = T.boot(function(m)
        m.state.class = "DRUID"
        m.state.spellNames = { [1126] = "Mark of the Wild" }
        m.state.spellbook = { "Mark of the Wild" }
    end)
    assertFalse(era.ns.isForever, "era")
    assertFalse(era.ns.isTBC, "era is not tbc")
    assertEqual(era.ns.entryByKey[1126].dur, 1800, "era data tier")
    assertFalse(registered(era, "UNIT_SPELLCAST_SUCCEEDED"), "era skips the chatty cast event")
    assertTrue(era.ns.ClicksEnabled(), "era icons clickable by default")

    local tbc = T.boot(function(m)
        m.WOW_PROJECT_ID = 5
        m.GetBuildInfo = buildInfo(20506, "69795")
        m.state.class = "DRUID"
    end)
    assertFalse(tbc.ns.isForever, "tbc anniversary")
    assertTrue(tbc.ns.isTBC, "tbc detected")

    -- the MAINLINE id is no Forever signal any more
    local retail = T.boot(function(m)
        m.WOW_PROJECT_MAINLINE, m.WOW_PROJECT_ID = 1, 1
        m.GetBuildInfo = buildInfo(120100, "69933")
        m.state.class = "DRUID"
    end)
    assertFalse(retail.ns.isForever, "retail")
end)

-- The rule row by row: { Interface number, WOW_PROJECT_ID,
-- WOW_PROJECT_CAMELOT, isForever }. Each row boots the plain Era mock (no
-- spell data) with WOW_PROJECT_MAINLINE = 1 as on every live client, so
-- only these three inputs vary. That mock boots cleanly whichever way the
-- flag goes, which the print capture checks (Safecall reports a failed
-- init/login step through print): a broken boot shows up as one, never as
-- a flag verdict.
local RULE = {
    { 16001, 18, 18, true },    -- the live client (70170+)
    { 16001, 1, nil, true },    -- builds up to 70124
    { 16000, 1, nil, true },    -- band edges: 16000 inclusive ...
    { 19999, 1, nil, true },
    { 15999, 1, nil, false },
    { 20000, 1, nil, false },   -- ... 20000 exclusive
    { 26001, 18, 18, true },    -- the project id alone, out of band
    { 26001, 18, nil, true },   -- the literal 18 survives a renamed constant
    { 26001, 1, nil, false },   -- MAINLINE is no signal
    { 26001, nil, nil, false }, -- no id, no CAMELOT: nil must not match nil
    { 11509, 2, nil, false },   -- Classic Era
    { 20506, 5, nil, false },   -- TBC Anniversary
    { 120100, 1, nil, false },  -- Retail
}

for _, row in ipairs(RULE) do
    local interface, id, camelot, want = row[1], row[2], row[3], row[4]
    test(string.format("detection rule: Interface %d, ID %s, CAMELOT %s -> %s", interface,
        tostring(id), tostring(camelot), want and "Forever" or "not Forever"), function()
        local printed = {}
        local b = T.boot(function(m)
            m.print = function(s) printed[#printed + 1] = tostring(s) end
            m.GetBuildInfo = buildInfo(interface)
            m.WOW_PROJECT_MAINLINE, m.WOW_PROJECT_ID, m.WOW_PROJECT_CAMELOT = 1, id, camelot
        end)
        assertEqual(#printed, 0, "clean boot: " .. table.concat(printed, " | "))
        assertEqual(b.ns.isForever, want, "isForever")
    end)
end
