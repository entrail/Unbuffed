local _, ns = ...

-- Trackable class buffs, curated for Classic Era (Vanilla), TBC Anniversary
-- and WoW Forever (which keeps the Vanilla rank-1 spell ids).
--
-- Identity is the line's RANK-1 SPELL ID; at runtime the localized name is
-- resolved via ns.api.GetSpellName(id) and matched against spellbook + aura names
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

--   defaultCombat  the "check when" rule a FRESH config starts with ("combat" /
--          "nocombat"; default "always"). Seals only matter while fighting.
--   defaultWarn  automatic warn threshold in seconds, instead of the tier
--          derived from the duration (a 30 s seal would warn at 10 s -
--          a third of its life)
--   forever  WoW Forever overrides, merged over the line by ns.ResolveLine:
--          a table replaces single fields there (`false` clears one, e.g.
--          race = false lifts a race lock), `forever = false` drops the
--          whole line on Forever. Values verified against the Forever
--          client DB (tools/ForeverSpellData, build 1.60.1.69913).
--   foreverOnly true = the line exists on Forever only
--   tankOnly  default of the per-buff "Tanks" rule (cfg.tankOnly):
--          "instance" / "always" = while my group has a member with the
--          TANK role (inside an instance / anywhere), the buff is only
--          wanted on tanks (Thorns). No group / no tank -> no effect.
--   noRoles  group roles that get nothing from the buff, e.g.
--          { HEALER = true } on Might (holy paladin, resto druid/shaman -
--          classes the noTargets list cannot exclude). Gates my party
--          bars, my own copy and incoming buffs; no role set -> no effect.
--   optIn  true = never tracked by default, like a non-default mutex member
--          (Forever's 3 min Fear Ward: a utility cast, not a maintenance buff)

-- stable iteration order for cross-class features (US-41)
ns.CLASS_ORDER = { "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR" }

ns.BUFF_LINES = {
    DRUID = {
        { id = 1126,  lvl = 1,   dur = 1800, others = true, group = "motw", forever = { dur = 3600 } },  -- Mark of the Wild
        { id = 21849, lvl = 50, dur = 3600, others = true, group = "motw" },  -- Gift of the Wild
        { id = 467,   lvl = 6,  dur = 600,  others = true, tankOnly = "instance" }, -- Thorns
        { id = 16864, lvl = 20, dur = 600, talent = true, forever = false },                                  -- Omen of Clarity (talent)
        { id = 16689, lvl = 10, dur = 45, talent = true, forever = { talent = false } },                                   -- Nature's Grasp (talent)
    },
    HUNTER = {
        { id = 13165, lvl = 10, dur = 0, group = "aspect" },                  -- Aspect of the Hawk
        { id = 13163, lvl = 4, dur = 0, group = "aspect" },                  -- Aspect of the Monkey
        { id = 5118,  lvl = 20, dur = 0, group = "aspect" },                  -- Aspect of the Cheetah
        { id = 13161, lvl = 30, dur = 0, group = "aspect" },                  -- Aspect of the Beast
        { id = 13159, lvl = 40, dur = 0, group = "aspect" },                  -- Aspect of the Pack
        { id = 20043, lvl = 46, dur = 0, group = "aspect" },                  -- Aspect of the Wild
        { id = 34074, lvl = 64, dur = 0, group = "aspect", tbc = true },      -- Aspect of the Viper
        { id = 19506, lvl = 30, dur = 1800, talent = true },                                    -- Trueshot Aura (talent)
        -- tracking: joins the shared "tracking" entry (ns.GENERAL_LINES)
        { id = 1494,  lvl = 1,  dur = 0, tracking = true, group = "tracking" }, -- Track Beasts
        { id = 19883, lvl = 10, dur = 0, tracking = true, group = "tracking" }, -- Track Humanoids
        { id = 19884, lvl = 18, dur = 0, tracking = true, group = "tracking" }, -- Track Undead
        { id = 19885, lvl = 24, dur = 0, tracking = true, group = "tracking" }, -- Track Hidden
        { id = 19880, lvl = 26, dur = 0, tracking = true, group = "tracking" }, -- Track Elementals
        { id = 19878, lvl = 32, dur = 0, tracking = true, group = "tracking" }, -- Track Demons
        { id = 19882, lvl = 40, dur = 0, tracking = true, group = "tracking" }, -- Track Giants
        { id = 19879, lvl = 50, dur = 0, tracking = true, group = "tracking" }, -- Track Dragonkin
    },
    MAGE = {
        -- noTargets: classes NOT buffed by default (per-buff right-click
        -- menu can override); mana-less classes gain nothing from int
        { id = 1459,  lvl = 1,  dur = 1800, others = true, group = "int", noTargets = { WARRIOR = true, ROGUE = true }, forever = { dur = 3600 } }, -- Arcane Intellect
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
        { id = 19740, lvl = 4, dur = 300, others = true, group = "might", pool = "blessing", noTargets = { MAGE = true, PRIEST = true, WARLOCK = true }, noRoles = { HEALER = true }, forever = { dur = 3600 } },  -- Blessing of Might
        { id = 25782, lvl = 52, dur = 900, others = true, group = "might", pool = "blessing", noTargets = { MAGE = true, PRIEST = true, WARLOCK = true }, noRoles = { HEALER = true }, forever = { dur = 3600 } },  -- Greater Blessing of Might
        { id = 19742, lvl = 14, dur = 300, others = true, group = "wisdom", pool = "blessing", noTargets = { WARRIOR = true, ROGUE = true }, forever = { dur = 3600 } }, -- Blessing of Wisdom
        { id = 25894, lvl = 54, dur = 900, others = true, group = "wisdom", pool = "blessing", noTargets = { WARRIOR = true, ROGUE = true }, forever = { dur = 3600 } }, -- Greater Blessing of Wisdom
        { id = 20217, lvl = 20, dur = 300, others = true, group = "kings", pool = "blessing", talent = true, forever = { dur = 3600, talent = false } },  -- Blessing of Kings (talent)
        { id = 25898, lvl = 60, dur = 900, others = true, group = "kings", pool = "blessing", talent = true, forever = { dur = 3600, talent = false } },  -- Greater Blessing of Kings
        { id = 1038,  lvl = 26, dur = 300, others = true, group = "salv", pool = "blessing", forever = { dur = 3600 } },   -- Blessing of Salvation
        { id = 25895, lvl = 60, dur = 900, others = true, group = "salv", pool = "blessing", forever = { dur = 3600 } },   -- Greater Blessing of Salvation
        { id = 19977, lvl = 40, dur = 300, others = true, group = "light", pool = "blessing", forever = { dur = 3600 } },  -- Blessing of Light
        { id = 25890, lvl = 60, dur = 900, others = true, group = "light", pool = "blessing", forever = { dur = 3600 } },  -- Greater Blessing of Light
        { id = 20911, lvl = 30, dur = 300, others = true, group = "sanc", pool = "blessing", talent = true, forever = false },   -- Blessing of Sanctuary (talent)
        { id = 25899, lvl = 60, dur = 900, others = true, group = "sanc", pool = "blessing", talent = true, forever = false },   -- Greater Blessing of Sanctuary
        { id = 465,   lvl = 1,  dur = 0, group = "aura" },                    -- Devotion Aura
        { id = 7294,  lvl = 16, dur = 0, group = "aura" },                    -- Retribution Aura
        { id = 19746, lvl = 22, dur = 0, group = "aura" },                    -- Concentration Aura
        { id = 19876, lvl = 28, dur = 0, group = "aura" },                    -- Shadow Resistance Aura
        { id = 19888, lvl = 32, dur = 0, group = "aura" },                    -- Frost Resistance Aura
        { id = 19891, lvl = 36, dur = 0, group = "aura" },                    -- Fire Resistance Aura
        { id = 20218, lvl = 30, dur = 0, group = "aura", talent = true, forever = false },                    -- Sanctity Aura (talent)
        { id = 32223, lvl = 62, dur = 0, group = "aura", tbc = true },        -- Crusader Aura
        { id = 25780, lvl = 16, dur = 1800 },                                    -- Righteous Fury
        -- tracking, opt-in on its own (see ns.GENERAL_LINES)
        { id = 5502,  lvl = 20, dur = 0, tracking = true, group = "tracking", optIn = true }, -- Sense Undead
        -- Seals: ONE entry, any active seal satisfies it; the icon suggests the
        -- seal last used (like aspects and auras). 30 s combat buffs, so a fresh
        -- config only checks them IN COMBAT and warns 5 s before the end.
        -- Era / TBC: Judgement consumes the seal, the aura scan simply sees it
        -- go. Forever: Judgement does NOT consume it (client tooltip + in-game
        -- 2026-09-19), and with auras secret mid-fight the 30 s are timed from
        -- my own cast (ns.NoteOwnCast) - verified readable in combat there.
        { id = 20154, lvl = 1,  dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5 }, -- Seal of Righteousness
        { id = 21082, lvl = 6,  dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5 }, -- Seal of the Crusader
        { id = 1311649, lvl = 10, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, foreverOnly = true }, -- Seal of Fury (new on Forever)
        { id = 20375, lvl = 20, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, talent = true }, -- Seal of Command (talent)
        { id = 20164, lvl = 22, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5 }, -- Seal of Justice
        { id = 20165, lvl = 30, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5 }, -- Seal of Light
        { id = 20166, lvl = 38, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5 }, -- Seal of Wisdom
        { id = 31892, lvl = 64, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, tbc = true }, -- Seal of Blood (Horde)
        { id = 31801, lvl = 64, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, tbc = true }, -- Seal of Vengeance (Alliance)
        { id = 348700, lvl = 70, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, tbc = true }, -- Seal of the Martyr (Alliance)
        { id = 348704, lvl = 70, dur = 30, group = "seal", defaultCombat = "combat", defaultWarn = 5, tbc = true }, -- Seal of Corruption (Horde)
    },
    PRIEST = {
        { id = 1243,  lvl = 1,  dur = 1800, others = true, group = "fort", forever = { dur = 3600 } },  -- Power Word: Fortitude
        { id = 21562, lvl = 48, dur = 3600, others = true, group = "fort" },  -- Prayer of Fortitude
        { id = 14752, lvl = 30, dur = 1800, others = true, group = "spirit", noTargets = { WARRIOR = true, ROGUE = true }, talent = true, forever = { dur = 3600, talent = false } }, -- Divine Spirit (talent)
        { id = 27681, lvl = 60, dur = 3600, others = true, group = "spirit", noTargets = { WARRIOR = true, ROGUE = true }, talent = true, forever = { talent = false } }, -- Prayer of Spirit
        { id = 976,   lvl = 30, dur = 600,  others = true, group = "shadowprot" }, -- Shadow Protection
        { id = 27683, lvl = 56, dur = 1200, others = true, group = "shadowprot" }, -- Prayer of Shadow Protection
        { id = 588,   lvl = 12, dur = 600 },                                  -- Inner Fire
        -- racial lines (trainer-taught, race-locked; IDs + levels verified
        -- against RankTips TrainData & vendored WhatsTraining, 2026-08-18).
        -- Era-only race locks: TBC 2.3 opened Fear Ward to all priests
        -- (the race gate is skipped on the TBC client, see Tracker.lua).
        -- Feedback (Human) and Elune's Grace (Night Elf) are 15 s combat
        -- cooldowns, not maintenance buffs -> deliberately not listed.
        { id = 6346,  lvl = 20, dur = 600, others = true, race = "Dwarf", forever = { dur = 180, race = false, others = false, optIn = true } },   -- Fear Ward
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
        { id = 408510, lvl = 20, dur = 600, group = "shield", talent = true, foreverOnly = true }, -- Water Shield (Forever talent)
        { id = 974,   lvl = 50, dur = 600, others = true, tbc = true, talent = true }, -- Earth Shield (41-pt resto talent)
        -- US-54 weapon imbues: cast onto the weapon, tracked per equipped
        -- slot via GetWeaponEnchantInfo (see the ROGUE poisons above);
        -- mutex-style pick of the preferred imbue per slot, Rockbiter
        -- (the level-1 imbue) stays the default. Ids/levels verified
        -- against WhatsTraining (2026-08-18).
        { id = 8017, lvl = 1,  dur = 300, weapon = true, mutex = "imbue", mutexDefault = true, forever = { dur = 3600 } }, -- Rockbiter Weapon
        { id = 8024, lvl = 10, dur = 300, weapon = true, mutex = "imbue", forever = { dur = 3600 } }, -- Flametongue Weapon
        { id = 8033, lvl = 20, dur = 300, weapon = true, mutex = "imbue", forever = { dur = 3600 } }, -- Frostbrand Weapon
        { id = 8232, lvl = 30, dur = 300, weapon = true, mutex = "imbue", forever = { dur = 3600 } }, -- Windfury Weapon
    },
    WARLOCK = {
        -- same shape as the mage armors: Skin -> Demon Armor upgrades in
        -- place, Fel Armor (TBC) is a real either/or choice
        { id = 687,   lvl = 1,  dur = 1800, group = "demonarmor", upgrade = true, mutex = "armor", mutexDefault = true }, -- Demon Skin
        { id = 706,   lvl = 20, dur = 1800, group = "demonarmor", upgrade = true, mutex = "armor" }, -- Demon Armor
        { id = 28176, lvl = 62, dur = 1800, mutex = "armor", tbc = true },    -- Fel Armor
        -- tracking, opt-in on its own (see ns.GENERAL_LINES)
        { id = 5500,  lvl = 24, dur = 0, tracking = true, group = "tracking", optIn = true }, -- Sense Demons
    },
    WARRIOR = {
        { id = 6673,  lvl = 1,  dur = 120, forever = { dur = 180 } },                                  -- Battle Shout
        { id = 469,   lvl = 68, dur = 120, tbc = true },                      -- Commanding Shout
    },
}

-- English names of every line others can cast on me (others = true), for the
-- party ask: servers are multilingual, so the ask is always English, and the
-- client only knows spell names in its own language. OUTGOING CHAT ONLY -
-- never match anything against these.
ns.ENGLISH_BUFF_NAMES = {
    [1126] = "Mark of the Wild",
    [21849] = "Gift of the Wild",
    [467] = "Thorns",
    [1459] = "Arcane Intellect",
    [23028] = "Arcane Brilliance",
    [604] = "Dampen Magic",
    [1008] = "Amplify Magic",
    [19740] = "Blessing of Might",
    [25782] = "Greater Blessing of Might",
    [19742] = "Blessing of Wisdom",
    [25894] = "Greater Blessing of Wisdom",
    [20217] = "Blessing of Kings",
    [25898] = "Greater Blessing of Kings",
    [1038] = "Blessing of Salvation",
    [25895] = "Greater Blessing of Salvation",
    [19977] = "Blessing of Light",
    [25890] = "Greater Blessing of Light",
    [20911] = "Blessing of Sanctuary",
    [25899] = "Greater Blessing of Sanctuary",
    [1243] = "Power Word: Fortitude",
    [21562] = "Prayer of Fortitude",
    [14752] = "Divine Spirit",
    [27681] = "Prayer of Spirit",
    [976] = "Shadow Protection",
    [27683] = "Prayer of Shadow Protection",
    [6346] = "Fear Ward",
    [974] = "Earth Shield",
}
ns.ENGLISH_CLASS_NAMES = {
    DRUID = "Druid", HUNTER = "Hunter", MAGE = "Mage", PALADIN = "Paladin", PRIEST = "Priest",
    ROGUE = "Rogue", SHAMAN = "Shaman", WARLOCK = "Warlock", WARRIOR = "Warrior",
}

-- Lines every class can have, merged in front of the class's own lines by
-- ns.BuildEntries (so the shared groups get the same config key for all).
--
-- tracking  true = a minimap TRACKING spell, not an aura: state comes from
--          ns.api.ActiveTracking() (C_Minimap tracking list, on Era, TBC and
--          Forever). All tracking lines - professions, the dwarf racial and
--          the class ones above - share ONE "tracking" entry: the classic
--          clients run a single tracking at a time, so any active one
--          satisfies it and the icon suggests the one used last. The usual
--          spellbook gate makes each line exist only with its profession /
--          race / class rank (Find Fish: TBC + Forever, from a book item).
--          A line marked optIn (paladin Sense Undead, warlock Sense Demons)
--          does not switch the entry on by itself: a character whose only
--          tracking is one of those starts with it unticked.
-- consumable true = an aura from an item (food), no spellbook gate, never
--          cast by a click. Matched by aura NAME like everything else; the
--          names come from these ids at runtime. Ids from the 1.15.9 client
--          DB (food item -> triggered aura); "Well Fed" covers most food on
--          every client, the rest are the differently named food buffs.
--          "Mana Regeneration" (Nightfin Soup) shares its name with
--          Mageblood Potion - with that elixir up, the food reminder is
--          satisfied too (accepted: both are worn together in raids).
-- defaultWhere  the "check where" rule a fresh config starts with
ns.GENERAL_LINES = {
    { id = 2383,  lvl = 1, dur = 0, tracking = true, group = "tracking" }, -- Find Herbs (Herbalism)
    { id = 2580,  lvl = 1, dur = 0, tracking = true, group = "tracking" }, -- Find Minerals (Mining)
    { id = 2481,  lvl = 1, dur = 0, tracking = true, group = "tracking" }, -- Find Treasure (Dwarf racial)
    { id = 43308, lvl = 1, dur = 0, tracking = true, group = "tracking" }, -- Find Fish (TBC / Forever)
    -- food: checked everywhere by default - Forever's Well Fed also gives
    -- bonus XP, which matters most while questing (dungeon mob XP is low);
    -- at max level "instance" may suit better (user, 2026-11-28). Out of
    -- combat only: nobody can eat mid-fight
    { id = 19705, lvl = 1, dur = 900, consumable = true, group = "wellfed", defaultCombat = "nocombat" }, -- Well Fed
    { id = 18192, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Increased Agility (Grilled Squid)
    { id = 18191, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Increased Stamina (Mightfish)
    { id = 18193, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Increased Spirit (Hot Smoked Bass)
    { id = 22730, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Increased Intellect (Runn Tum Tuber)
    { id = 18194, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Mana Regeneration (Nightfin Soup)
    { id = 18222, lvl = 1, dur = 600, consumable = true, group = "wellfed" }, -- Health Regeneration (Sunscale Salmon)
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

-- The line as it applies to THIS client, or nil when it does not exist here.
-- Every consumer goes through this instead of reading line.tbc itself.
-- Forever merges the line's `forever` overrides into a (cached) copy; the
-- id stays the same, so config keys are shared across flavors.
local resolved = {}
function ns.ResolveLine(line)
    if ns.isForever then
        if line.forever == false or line.tbc then return nil end
        local overrides = line.forever
        if not overrides then return line end
        local copy = resolved[line]
        if not copy then
            copy = {}
            for k, v in pairs(line) do copy[k] = v end
            for k, v in pairs(overrides) do
                if v == false then copy[k] = nil else copy[k] = v end
            end
            copy.forever = nil
            resolved[line] = copy
        end
        return copy
    end
    if line.foreverOnly then return nil end
    if line.tbc and not ns.isTBC then return nil end
    return line
end
