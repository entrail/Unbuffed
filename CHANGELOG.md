# Changelog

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
