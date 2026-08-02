# Changelog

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
