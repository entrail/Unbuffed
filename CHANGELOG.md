# Changelog

## v1.9.1 (2026-11-30)

- WoW Forever: the tracking reminder now also appears for characters
  whose only tracking comes from a profession (Find Minerals, Find Herbs),
  e.g. a warlock miner. Forever keeps profession spells on the
  spellbook's Professions page, which Unbuffed did not read; hunters and
  paladins only got the entry through their class tracking.

## v1.9.0 (2026-11-28)

- New rule in the "Check when & where" picker: **Major cities** - "Not in
  major cities" keeps a buff's reminder quiet while you stand in a capital
  (Stormwind, Ironforge, Darnassus, Orgrimmar, Thunder Bluff, Undercity).
  It works on top of
  the when / where rules, for your own buffs, incoming buffs and the party
  bars, and can be set per buff or for a whole section at once. The
  button shows it as "nc", e.g. "Always (rng nc)". Off by default.

## v1.8.0 (2026-11-28)

- New: **Tracking** reminder - an icon when no tracking is running. It
  covers Find Herbs (Herbalism), Find Minerals (Mining), Find Treasure
  (Dwarves), Find Fish (TBC / Forever) and the hunter tracks (Beasts,
  Humanoids, Undead, Hidden, Elementals, Demons, Giants, Dragonkin), and
  only appears if you actually have one of them. The game runs one
  tracking at a time, so any of them counts; the icon suggests (and a
  click casts) the one you used last. Paladin Sense Undead and warlock
  Sense Demons count too, but on their own they start unticked.
- New: **Well Fed** reminder for every character - "Well Fed" and the
  food buffs with other names (Grilled Squid, Nightfin Soup, Runn Tum
  Tuber Surprise, ...). Checked everywhere and out of combat by default
  (nobody can eat mid-fight); at max level you may prefer "Check where:
  in instances" in `/unbuffed`.
- Fixed (Forever): with the default "in range" rule, buffs from party
  members far away in the open world were reported missing again, and
  party bars showed members miles away. The game's distance check gives
  addons no answer there, and Unbuffed then treated everyone as in range.
  It now also asks the party member's position, so members more than 40
  yards away are left alone again, and anyone out of sight never counts
  as nearby. `/unbuffed adebug party1` shows which check decided and the
  distance.

## v1.7.0 (2026-11-24)

- New: **WoW Forever** support (client 1.60.1). Forever runs on the
  modern game engine, where the classic spell, buff and spellbook functions
  no longer exist; Unbuffed now talks to every client through one small
  compatibility layer, so Classic Era and TBC behave exactly as before.
- Forever, in combat: the game hides most buffs from addons for the
  length of a fight - your own included. Unbuffed keeps the last state it
  could read and carries it through the fight: countdowns keep ticking, a
  buff that runs out still raises its icon, weapon imbues and poisons stay
  fully live, a buff you recast yourself or cast on a party member clears
  its icon, and a buff that ends EARLY (cancelled, dispelled, used up)
  raises its icon at once - the game still says which buffs are on you,
  just not what they are. A buff somebody else casts on you mid-fight
  only shows once combat ends. The icon tooltip says so while it applies.
- Forever: buffs are read one by one. The game hides some buffs from
  addons even out of combat; a single one of those used to make the whole
  read fail, and Unbuffed then fell back to an old picture - Righteous
  Fury showed as missing right after a recast, or not at all after it had
  dropped. Such buffs are now simply skipped.
- Forever: the "in range" rule no longer throws errors in a group. The
  game's range check only answers addons with hidden values there, so
  Unbuffed measures the distance to the party member instead. The error
  also stopped the whole display from updating, which made icons appear
  and disappear at random while grouped.
- Forever: party bars no longer vanish mid-fight. The modern engine
  reports "the group changed" constantly, and Unbuffed forgot everything
  it knew about your party members each time - with buffs hidden in
  combat, their bars then stayed empty until the fight ended. It now only
  forgets a member when a different player takes that party slot.
- Forever: icons are **display only** - no click-to-cast there (the
  game's addon rules on the modern engine make it unreliable). Without
  clickable icons nothing pins an icon to a fixed slot during a fight, so
  the icons always pack from the first position, in combat too. Asking for
  a buff in party chat and the dismiss menu keep working. On Era / TBC
  icons stay clickable; `/unbuffed clicks off` turns that off there.
- New: errors are kept in the saved variables (`/unbuffed errors` lists
  them, `/unbuffed errors clear` empties the list), and `/unbuffed adebug`
  (or `/unbuffed adebug party1`) shows which buffs the game lets addons
  read right now, plus range and the party bar for a group member.
- Forever data, checked against the beta client database: single-target
  Mark of the Wild, Arcane Intellect, Fortitude and Divine Spirit last an
  hour, as do all blessings; Blessing of Kings, Divine Spirit and Nature's
  Grasp are baseline; Omen of Clarity is a passive there and is no longer
  tracked; Blessing of Sanctuary and Sanctity Aura do not exist; shaman
  weapon imbues last an hour; Battle Shout lasts 3 minutes; Water Shield is
  a Restoration talent; Horde paladins and Alliance shamans are real, so
  neither faction filters the other's class out anymore.
- Forever: Fear Ward lasts only 3 minutes there and every priest can learn
  it. It is no longer a buff others "owe" you; priests can still tick it
  for themselves, but it stays silent until they do.
- New (all clients): **paladin seals**. One icon covers every seal - any
  active seal satisfies it, and the icon suggests the seal you used last.
  Seals only matter while fighting, so by default the reminder is checked
  in combat only and warns 5 seconds before the seal runs out; both can be
  changed per buff like everything else. On Era and TBC a judged seal is
  seen dropping at once. On Forever Judgement no longer consumes the seal,
  and since the game hides buffs mid-fight there, the 30 seconds are timed
  from your own cast. Includes the new Seal of Fury on Forever.
- Fixed (all clients): inside a dungeon, buffs from a class whose player
  had not zoned in yet were already shown as missing. The game's phase
  check does not cover "still outside the instance"; Unbuffed now also
  compares the member's map with yours (floors of the same dungeon count
  as inside).
- Fixed (Era): Blessing of Kings was considered available from level 14 and
  Divine Spirit only from level 40 - the talents come at 20 and 30. Prayer
  of Shadow Protection was treated as TBC-only although the codex exists on
  Era. Trueshot Aura and Righteous Fury now start with their real 30 minute
  duration instead of learning it from the first cast.

## v1.6.1 (2026-09-14)

- Changed: inside an instance, an incoming buff (one another class casts
  on you) is only reported missing once a party member who can cast it
  has actually zoned in. Members still outside are in a different phase
  (the swirl icon on their party frame) and can't buff you yet, so the
  reminder waits for them instead of nagging while the group is still
  gathering. Applies to the default "in range" rule, which otherwise
  ignores distance inside instances; "everywhere" and "in instances
  only" behave as before.

## v1.6.0 (2026-08-30)

- New: settings profiles. All characters share one account-wide setup by
  default; ticking "This character only" at the top of `/unbuffed` gives
  the current character its own separate copy (seeded from the settings
  active at that moment), and "Copy from…" replaces it with a copy of
  another character's setup — or of the account-wide one. Unticking
  returns to the shared setup and keeps the character's copy for later.
  Existing settings carry over unchanged as the account-wide setup.
- New: the party-bar preview now labels each bar "Party member 1…4", so
  it's clear which bar belongs to which future group slot while
  positioning.
- New: clicking an incoming-buff icon that is still ticking down no
  longer claims the buff is missing — a second, separate chat message is
  sent instead ("{buff} runs out in {time} - {player} rebuff me
  please?"), with the remaining time filled in. Both messages are
  editable in the settings; the new {time} tag carries the countdown.
- Fixed: a party member beyond visual range (~100 yards, typically deep
  in a dungeon where the addon deliberately doesn't apply the 40-yard
  gate) could show as missing every buff — the game simply returns no
  aura data at that distance. No data now means no bar, the same as for
  offline or dead members.

## v1.5.0 (2026-08-22)

- New: weapon temp enchants are now tracked. Shamans get reminded of their
  weapon imbues (Rockbiter, Flametongue, Frostbrand, Windfury) and rogues
  of their poisons — per equipped weapon, so dual-wielders see main-hand
  and off-hand separately, and nothing shows for a shield or held frill.
  Like the mage armors, each weapon is an either-or choice in the settings:
  any enchant on the weapon satisfies the reminder, and the one you tick is
  what the icon shows and what a click applies. Clicking a poison uses the
  best rank in your bags; imbues are cast like any other buff.
- New: priest racial buffs — Fear Ward (Dwarf), Touch of Weakness (Undead)
  and Shadowguard (Troll). Group reminders know which race provides them,
  so you'll only be told to ask for Fear Ward if a Dwarf priest of the
  right level is actually in your group.
- New: setting "Warn at" to 0 is now a real choice meaning "no countdown —
  only remind me once the buff is gone". Leaving the box empty keeps the
  automatic default, as before.
- Fixed: an expiring weapon enchant's reminder could briefly vanish and
  reappear (the game occasionally reports a bad remaining time); the
  countdown now rides through those readings.
- Config window: typing in a Warn-at box now shows a small OK button until
  the value is saved, so it's clear when the change has taken effect.

## v1.4.0 (2026-08-16)

- Russian (ruRU) is now supported: the reminder tooltips, the right-click
  dismiss menus and the whole settings window are translated, using
  Blizzard's own in-game wording. Buff names themselves have always come
  from the game client, so those were already in your language.

## v1.3.0 (2026-08-14)

- Fixed: click-to-buff broke during combat on current game clients
  (`ADDON_ACTION_BLOCKED: Button:EnableMouse()` spam, and icons that
  stopped casting when clicked — sometimes staying dead even after the
  fight). The game now forbids switching a secure button's mouse on or off
  mid-combat, so the click targets are armed and switched on when the fight
  starts and an invisible, fully insecure cover frame handles the mid-fight
  on/off duty instead. Asking for buffs in party chat was never affected.
- Fixed: tooltips always showed Rank 1 of a buff. They now show the highest
  rank you know — the one a click actually casts.
- Mage/Warlock armors are now an either-or choice in the settings: only one
  armor can be tracked at a time (like Dampen vs Amplify Magic). The
  Frost/Ice Armor line stays on by default; if you were using Mage Armor
  (or Fel Armor on TBC), your choice is carried over automatically.
- Frost Armor upgrades in place: once you train Ice Armor at 30, the
  reminder shows, tooltips and casts Ice Armor — no more Rank-1 Frost Armor
  suggestions. Same for Warlock's Demon Skin → Demon Armor at 20.

## v1.2.0 (2026-08-02)

- Clicking a reminder icon now buffs you (and your party members) **during
  combat** as well, not just out of it.
- New options under "Allow in combat": untick *Buffing* to make the bars
  click-through during a fight, or *Dismissing* to keep the right-click
  dismiss menu out of combat. Both are on by default. Asking for a rebuff
  in party chat is never blocked.
- Fixed: icons no longer got stuck on screen during a fight. Buffs you or
  your party members received mid-combat kept showing as missing until the
  fight ended.
- Icons now hold their position for the duration of a fight — a buff that
  comes back leaves its slot empty rather than making the rest of the row
  shift under your cursor. They close ranks again when combat ends.
- Unlocking the bars no longer fights with the click targets: while
  unlocked, a drag always moves the bar instead of casting.

## v1.1.3 (2026-07-24)

- Re-release of 1.1.2 (the 1.1.2 package never got built). No in-game
  changes.

## v1.1.2 (2026-07-24)

- Maintenance release: release notes now come from a curated changelog
  instead of raw commit output. No in-game changes.

## v1.1.1 (2026-07-24)

- The "check where" rule now defaults to open-world range gating: party buff
  checks only nag about members who are actually in range while out in the
  world, instead of everyone in the group.

## v1.1.0 (2026-07-24)

- New pulse bounce mode for reminder icons.
- New "check where" rule: choose whether buffs are checked in instances,
  in the open world (with range gating), or everywhere.
- Classic Era only for now: dropped the TBC interface flag.

## v1.0.0 (2026-07-24)

- Party bars: "Move together" now works together with "Attach to frames".
- Added Earth Shield (TBC shaman talent buff, castable on others).

## v0.1.0 (2026-07-23)

- Initial release. Bouncing reminders for missing and expiring buffs —
  yours, your party's on you, and yours on your party. Everything is
  tracked by default; no setup needed.
