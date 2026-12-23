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

test("weapon lines: per-slot mutex choice is well-formed", function()
    -- US-54: every weapon line must join a mutex (the per-slot either/or
    -- choice) with exactly ONE default member, and poison lines need their
    -- ranked item-id list for the click-to-apply macro
    local b = T.boot()
    for class, lines in pairs(b.ns.BUFF_LINES) do
        local defaults = {}
        for i, line in ipairs(lines) do
            if line.weapon then
                local where = class .. "[" .. i .. "]"
                assertTrue(type(line.mutex) == "string", where .. " weapon line without mutex")
                assertTrue(line.dur > 0, where .. " weapon line without duration")
                if line.mutexDefault then
                    defaults[line.mutex] = (defaults[line.mutex] or 0) + 1
                end
                if line.items then
                    assertTrue(#line.items > 0, where .. " empty items list")
                    for _, id in ipairs(line.items) do
                        assertTrue(type(id) == "number" and id > 0, where .. " bad item id")
                    end
                end
            end
        end
        for mutex, n in pairs(defaults) do
            assertEqual(n, 1, class .. " mutex '" .. mutex .. "' default count")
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

test("BuffRanks: every buff others cast has a rank chain on every flavor", function()
    local b = T.boot()
    for _, flavor in ipairs({ "Vanilla", "TBC", "Forever" }) do
        local data = b.ns.BUFF_RANKS[flavor]
        assertTrue(type(data) == "table", flavor .. " missing")
        for _, class in ipairs(CLASSES) do
            for _, line in ipairs(b.ns.BUFF_LINES[class]) do
                if line.others then
                    local chain = data[line.id]
                    local where = flavor .. " " .. line.id
                    assertTrue(type(chain) == "table" and chain[1][1] == line.id, where .. ": no chain")
                    for i = 2, #chain do
                        assertTrue(chain[i][2] >= chain[i - 1][2], where .. ": levels not ascending")
                    end
                end
            end
        end
    end
end)

test("every buff others can cast has an English name for the party ask", function()
    local b = T.boot()
    for class, lines in pairs(b.ns.BUFF_LINES) do
        assertTrue(b.ns.ENGLISH_CLASS_NAMES[class], class)
        for _, line in ipairs(lines) do
            if line.others then assertTrue(b.ns.ENGLISH_BUFF_NAMES[line.id], "name for " .. line.id) end
        end
    end
end)
