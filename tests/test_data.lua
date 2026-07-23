-- BuffData integrity + DefaultWarn tier tests.
local T = UB_TEST
local test, assertEqual, assertTrue = T.test, T.assertEqual, T.assertTrue

local CLASSES = { "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR" }

test("all nine classes present with well-formed lines", function()
    local b = T.boot()
    local seen = {}
    for _, class in ipairs(CLASSES) do
        local lines = b.ns.BUFF_LINES[class]
        assertTrue(type(lines) == "table", class .. " missing")
        for i, line in ipairs(lines) do
            local where = class .. "[" .. i .. "]"
            assertTrue(type(line.id) == "number" and line.id > 0, where .. " bad id")
            assertTrue(type(line.dur) == "number" and line.dur >= 0, where .. " bad dur")
            assertTrue(not seen[line.id], where .. " duplicate id " .. line.id)
            seen[line.id] = true
            if line.group ~= nil then
                assertTrue(type(line.group) == "string", where .. " bad group")
            end
        end
    end
end)

test("groups have consistent flavor reachability", function()
    -- a group must have at least one non-tbc member, otherwise the entry
    -- key would differ between flavors for era characters
    local b = T.boot()
    for class, lines in pairs(b.ns.BUFF_LINES) do
        local groups = {}
        for _, line in ipairs(lines) do
            if line.group then
                groups[line.group] = groups[line.group] or false
                if not line.tbc then groups[line.group] = true end
            end
        end
        for g, hasEra in pairs(groups) do
            assertTrue(hasEra, class .. " group '" .. g .. "' has only TBC members")
        end
    end
end)

test("DefaultWarn follows the duration tiers", function()
    local b = T.boot()
    local warn = b.ns.DefaultWarn
    assertEqual(warn(45), 10, "45 s buff")
    assertEqual(warn(120), 10, "2 min buff")
    assertEqual(warn(300), 30, "5 min buff")
    assertEqual(warn(599), 30, "just under 10 min")
    assertEqual(warn(600), 60, "10 min buff")
    assertEqual(warn(1799), 60, "just under 30 min")
    assertEqual(warn(1800), 180, "30 min buff")
    assertEqual(warn(3600), 180, "60 min buff")
    assertEqual(warn(0), 0, "toggle aura never expires")
    assertEqual(warn(nil), 0, "nil duration")
end)
