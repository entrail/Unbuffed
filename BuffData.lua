local _, ns = ...

-- Trackable class buffs, curated for Classic Era (Vanilla) + TBC Anniversary.
--
-- Identity is the line's RANK-1 SPELL ID; at runtime the localized name is
-- resolved via GetSpellInfo(id) and matched against spellbook + aura names
-- (locale-safe: both sides come from the same client, nothing hardcoded).
-- Trainer-taught IDs verified against RankTips/vendor/WhatsTraining data
-- (2026-07-23); talent-granted IDs (marked "talent") curated by hand.
--
-- Fields per line:
--   id     rank-1 spell ID (identity; also the config key, see group note)
--   dur    base buff duration in seconds; 0 = no duration (toggle auras,
--          e.g. hunter aspects) -> only "missing" is ever shown.
--          Runtime-observed durations (durCache) override this value.
--   group  lines sharing a group string merge into ONE tracked entry
--          (either buff satisfies it); the FIRST group member's id is the
--          entry's config key.
--   upgrade true = later group members strictly supersede earlier ones
--          (Frost Armor -> Ice Armor): the entry's display identity and
--          suggested cast become the HIGHEST known member, not the first.
--   mutex  entries sharing a mutex string are an either/or choice; only one
--          is trackable at a time and, unlike normal entries, they are
--          opt-in (Dampen vs Amplify) ...
--   mutexDefault ... EXCEPT the member carrying this flag, which stays
--          tracked by default (the armor everyone starts with).
--   others true = castable on other players (unused by the MVP, feeds the
--          group scope US-40/41 later)
--   tbc    true = TBC-only line, skipped on the Era client
--   weapon true = weapon TEMP-ENCHANT line (US-54): not an aura - state is
--          read from GetWeaponEnchantInfo(), and one entry per EQUIPPED
--          weapon slot is generated at build time (mutex works per slot)
--   items  weapon lines only: the applicable poison ITEM ids, low -> high
--          rank, for the click-to-apply macro (best carried rank wins)
--   lvl    level at which rank 1 is learnable (trainer level, verified
--          against WhatsTraining; talent buffs use the MINIMUM possible
--          level, since other players' talents are not inspectable).
--          Gates incoming buffs: no nagging about Kings when the only
--          paladin in the party is level 5.
--   race   raceFile token of the ONLY race that can learn this line
--          ("Dwarf", "Troll", "Scourge" = Undead; locale-independent,
--          compared against select(2, UnitRace(unit))). Gates the
--          incoming side: only a party member of that race counts as a
--          provider. The own side needs nothing extra - the spellbook
--          scan already excludes racials the character cannot know.

-- stable iteration order for cross-class features (US-41)
ns.CLASS_ORDER = { "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR" }

ns.BUFF_LINES = {
    DRUID = {
        { id = 1126,  lvl = 1,   dur = 1800, others = true, group = "motw" },  -- Mark of the Wild
        { id = 21849, lvl = 50, dur = 3600, others = true, group = "motw" },  -- Gift of the Wild
        { id = 467,   lvl = 6,  dur = 600,  others = true },                  -- Thorns
        { id = 16864, lvl = 20, dur = 600, talent = true },                                  -- Omen of Clarity (talent)
        { id = 16689, lvl = 10, dur = 45, talent = true },                                   -- Nature's Grasp (talent)
    },
    HUNTER = {
        { id = 13165, lvl = 10, dur = 0, group = "aspect" },                  -- Aspect of the Hawk
        { id = 13163, lvl = 4, dur = 0, group = "aspect" },                  -- Aspect of the Monkey
        { id = 5118,  lvl = 20, dur = 0, group = "aspect" },                  -- Aspect of the Cheetah
        { id = 13161, lvl = 30, dur = 0, group = "aspect" },                  -- Aspect of the Beast
        { id = 13159, lvl = 40, dur = 0, group = "aspect" },                  -- Aspect of the Pack
        { id = 20043, lvl = 46, dur = 0, group = "aspect" },                  -- Aspect of the Wild
        { id = 34074, lvl = 64, dur = 0, group = "aspect", tbc = true },      -- Aspect of the Viper
        { id = 19506, lvl = 30, dur = 0, talent = true },                                    -- Trueshot Aura (talent)
    },
    MAGE = {
        -- noTargets: classes NOT buffed by default (per-buff right-click
        -- menu can override); mana-less classes gain nothing from int
        { id = 1459,  lvl = 1,  dur = 1800, others = true, group = "int", noTargets = { WARRIOR = true, ROGUE = true } }, -- Arcane Intellect
        { id = 23028, lvl = 56, dur = 3600, others = true, group = "int", noTargets = { WARRIOR = true, ROGUE = true } }, -- Arcane Brilliance
        -- armors are an either/or choice; Frost -> Ice is the same line
        -- renamed at 30, so those two stay ONE entry that upgrades
        { id = 168,   lvl = 1,  dur = 1800, group = "frostarmor", upgrade = true, mutex = "armor", mutexDefault = true }, -- Frost Armor
        { id = 7302,  lvl = 30, dur = 1800, group = "frostarmor", upgrade = true, mutex = "armor" }, -- Ice Armor
        { id = 6117,  lvl = 34, dur = 1800, mutex = "armor" },                -- Mage Armor
        { id = 30482, lvl = 62, dur = 1800, mutex = "armor", tbc = true },    -- Molten Armor
        -- Dampen/Amplify overwrite each other on a target (even from two
        -- mages) -> mutex: both listed, only one trackable at a time
        { id = 604,   lvl = 12, dur = 600,  others = true, mutex = "dampamp" }, -- Dampen Magic
        { id = 1008,  lvl = 18, dur = 600,  others = true, mutex = "dampamp" }, -- Amplify Magic
    },
    PALADIN = {
        -- pool "blessing": ONE blessing per paladin on a target; only as
        -- many "missing" icons show as there are (unconsumed) paladins,
        -- picked by the user's priority order (window rank tag)
        { id = 19740, lvl = 4, dur = 300, others = true, group = "might", pool = "blessing", noTargets = { MAGE = true, PRIEST = true, WARLOCK = true } },  -- Blessing of Might
        { id = 25782, lvl = 52, dur = 900, others = true, group = "might", pool = "blessing", noTargets = { MAGE = true, PRIEST = true, WARLOCK = true } },  -- Greater Blessing of Might
        { id = 19742, lvl = 14, dur = 300, others = true, group = "wisdom", pool = "blessing", noTargets = { WARRIOR = true, ROGUE = true } }, -- Blessing of Wisdom
        { id = 25894, lvl = 54, dur = 900, others = true, group = "wisdom", pool = "blessing", noTargets = { WARRIOR = true, ROGUE = true } }, -- Greater Blessing of Wisdom
        { id = 20217, lvl = 14, dur = 300, others = true, group = "kings", pool = "blessing", talent = true },  -- Blessing of Kings (talent)
        { id = 25898, lvl = 60, dur = 900, others = true, group = "kings", pool = "blessing", talent = true },  -- Greater Blessing of Kings
        { id = 1038,  lvl = 26, dur = 300, others = true, group = "salv", pool = "blessing" },   -- Blessing of Salvation
        { id = 25895, lvl = 60, dur = 900, others = true, group = "salv", pool = "blessing" },   -- Greater Blessing of Salvation
        { id = 19977, lvl = 40, dur = 300, others = true, group = "light", pool = "blessing" },  -- Blessing of Light
        { id = 25890, lvl = 60, dur = 900, others = true, group = "light", pool = "blessing" },  -- Greater Blessing of Light
        { id = 20911, lvl = 30, dur = 300, others = true, group = "sanc", pool = "blessing", talent = true },   -- Blessing of Sanctuary (talent)
        { id = 25899, lvl = 60, dur = 900, others = true, group = "sanc", pool = "blessing", talent = true },   -- Greater Blessing of Sanctuary
        { id = 465,   lvl = 1,  dur = 0, group = "aura" },                    -- Devotion Aura
        { id = 7294,  lvl = 16, dur = 0, group = "aura" },                    -- Retribution Aura
        { id = 19746, lvl = 22, dur = 0, group = "aura" },                    -- Concentration Aura
        { id = 19876, lvl = 28, dur = 0, group = "aura" },                    -- Shadow Resistance Aura
        { id = 19888, lvl = 32, dur = 0, group = "aura" },                    -- Frost Resistance Aura
        { id = 19891, lvl = 36, dur = 0, group = "aura" },                    -- Fire Resistance Aura
        { id = 20218, lvl = 30, dur = 0, group = "aura", talent = true },                    -- Sanctity Aura (talent)
        { id = 32223, lvl = 62, dur = 0, group = "aura", tbc = true },        -- Crusader Aura
        { id = 25780, lvl = 16, dur = 0 },                                    -- Righteous Fury
    },
    PRIEST = {
        { id = 1243,  lvl = 1,  dur = 1800, others = true, group = "fort" },  -- Power Word: Fortitude
        { id = 21562, lvl = 48, dur = 3600, others = true, group = "fort" },  -- Prayer of Fortitude
        { id = 14752, lvl = 40, dur = 1800, others = true, group = "spirit", noTargets = { WARRIOR = true, ROGUE = true }, talent = true }, -- Divine Spirit (talent)
        { id = 27681, lvl = 60, dur = 3600, others = true, group = "spirit", noTargets = { WARRIOR = true, ROGUE = true }, talent = true }, -- Prayer of Spirit
        { id = 976,   lvl = 30, dur = 600,  others = true, group = "shadowprot" }, -- Shadow Protection
        { id = 27683, lvl = 56, dur = 1200, others = true, group = "shadowprot", tbc = true }, -- Prayer of Shadow Protection
        { id = 588,   lvl = 12, dur = 600 },                                  -- Inner Fire
        -- racial lines (trainer-taught, race-locked; IDs + levels verified
        -- against RankTips TrainData & vendored WhatsTraining, 2026-08-18).
        -- Era-only race locks: TBC 2.3 opened Fear Ward to all priests
        -- (the race gate is skipped on the TBC client, see Tracker.lua).
        -- Feedback (Human) and Elune's Grace (Night Elf) are 15 s combat
        -- cooldowns, not maintenance buffs -> deliberately not listed.
        { id = 6346,  lvl = 20, dur = 600, others = true, race = "Dwarf" },   -- Fear Ward
        { id = 2652,  lvl = 10, dur = 600, race = "Scourge" },                -- Touch of Weakness (Undead)
        { id = 18137, lvl = 20, dur = 600, race = "Troll" },                  -- Shadowguard
    },
    ROGUE = {
        -- US-54 weapon poisons: identity is the poison-CRAFTING spell id
        -- (rank 1) - it lives in the spellbook, so the standard known-gate
        -- doubles as "has trained this poison" (the level-20 quest grants
        -- the first craft spells; nothing shows before that). The APPLIED
        -- poison is an item: `items` feeds the click-to-apply macro.
        -- lvl/craft-spell ids verified against WhatsTraining, item ids
        -- against AtlasLootClassic recipe data (2026-08-18).
        { id = 8681,  lvl = 20, dur = 1800, weapon = true, mutex = "poison", mutexDefault = true,
          items = { 6947, 6949, 6950, 8926, 8927, 8928 } },                   -- Instant Poison
        { id = 2835,  lvl = 30, dur = 1800, weapon = true, mutex = "poison",
          items = { 2892, 2893, 8984, 8985, 20844 } },                        -- Deadly Poison
        { id = 3420,  lvl = 20, dur = 1800, weapon = true, mutex = "poison",
          items = { 3775, 3776 } },                                           -- Crippling Poison
        { id = 5763,  lvl = 24, dur = 1800, weapon = true, mutex = "poison",
          items = { 5237, 6951, 9186 } },                                     -- Mind-numbing Poison
        { id = 13220, lvl = 32, dur = 1800, weapon = true, mutex = "poison",
          items = { 10918, 10920, 10921, 10922 } },                           -- Wound Poison
    },
    SHAMAN = {
        { id = 324,   lvl = 8,  dur = 600, group = "shield" },                -- Lightning Shield
        { id = 24398, lvl = 62, dur = 600, group = "shield", tbc = true },    -- Water Shield
        { id = 974,   lvl = 50, dur = 600, others = true, tbc = true, talent = true }, -- Earth Shield (41-pt resto talent)
        -- US-54 weapon imbues: cast onto the weapon, tracked per equipped
        -- slot via GetWeaponEnchantInfo (see the ROGUE poisons above);
        -- mutex-style pick of the preferred imbue per slot, Rockbiter
        -- (the level-1 imbue) stays the default. Ids/levels verified
        -- against WhatsTraining (2026-08-18).
        { id = 8017, lvl = 1,  dur = 300, weapon = true, mutex = "imbue", mutexDefault = true }, -- Rockbiter Weapon
        { id = 8024, lvl = 10, dur = 300, weapon = true, mutex = "imbue" }, -- Flametongue Weapon
        { id = 8033, lvl = 20, dur = 300, weapon = true, mutex = "imbue" }, -- Frostbrand Weapon
        { id = 8232, lvl = 30, dur = 300, weapon = true, mutex = "imbue" }, -- Windfury Weapon
    },
    WARLOCK = {
        -- same shape as the mage armors: Skin -> Demon Armor upgrades in
        -- place, Fel Armor (TBC) is a real either/or choice
        { id = 687,   lvl = 1,  dur = 1800, group = "demonarmor", upgrade = true, mutex = "armor", mutexDefault = true }, -- Demon Skin
        { id = 706,   lvl = 20, dur = 1800, group = "demonarmor", upgrade = true, mutex = "armor" }, -- Demon Armor
        { id = 28176, lvl = 62, dur = 1800, mutex = "armor", tbc = true },    -- Fel Armor
    },
    WARRIOR = {
        { id = 6673,  lvl = 1,  dur = 120 },                                  -- Battle Shout
        { id = 469,   lvl = 68, dur = 120, tbc = true },                      -- Commanding Shout
    },
}

-- Default "warn at" threshold (seconds) from a buff's duration (user tiers,
-- 2026-07-23). dur 0 (toggles) never expires -> no threshold.
function ns.DefaultWarn(dur)
    if not dur or dur <= 0 then return 0 end
    if dur < 300 then return 10 end        -- < 5 min
    if dur < 600 then return 30 end        -- 5 - 10 min
    if dur < 1800 then return 60 end       -- 10 - 30 min
    return 180                             -- >= 30 min
end
