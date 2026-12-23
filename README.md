# Unbuffed

**It shows the buffs you don't have — before you notice they're gone.**

Unbuffed is a buff reminder for WoW Classic Era / Hardcore, TBC Classic
(Anniversary) **and** WoW Forever. When a buff is **missing or about to run out**, an
icon appears on your screen — optionally **bouncing**, because a jumping
icon is impossible to miss. Buff up, and it disappears. No WeakAuras, no
setup per spell: Unbuffed already knows your class's buffs.

It watches in three directions:

- **Your own buffs** — Mark of the Wild, armors, aspects, shouts,
  auras, seals… every trackable buff of your class, auto-discovered from your
  spellbook. Expiring buffs show the **remaining time counting down**
  inside the icon; click an icon to **cast the buff on yourself** — in
  combat too, unless you turn that off.
- **Buffs from others (on you)** — the Fortitude, Intellect or blessing
  you *should* have when the right class is in your party. **Left-click
  the icon to ask in party chat** (one click asks for everything that
  class owes you, with a customizable message: *"Missing buff: {buff} -
  {player} rebuff me please?"* — the addon even prefers the paladin who
  has **not** blessed you yet). **Right-click to dismiss** a buff, a
  whole class, or everything for this group — lazy buffers stop hurting.
- **Your buffs on party members** — one small bar next to each party
  member showing what *they* are missing from you. **Click to buff
  exactly that player** (never miscasts on yourself).

## It knows the rules

- **Buff pairs count as one**: Gift of the Wild satisfies Mark of the
  Wild, Prayer of Fortitude satisfies Power Word: Fortitude — no false
  alarms while the group version is running.
- **One blessing per paladin**: with two paladins in the party you see at
  most two missing blessings, chosen by **your priority order** — and a
  blessing you didn't ask for still counts as that paladin being spent.
  As a paladin it works the same way round: a party member (or you)
  carrying *any* blessing of yours is done — Wisdom on the mage satisfies
  your priority-1 Kings — and an unblessed member only shows your top
  blessing for them, not all of them.
- **Dampen vs Amplify Magic** are exclusive on a target; Unbuffed lets
  you track exactly one.
- **Level-aware**: a level-5 paladin is never nagged about Blessing of
  Kings, and a fresh level-1 group stays silent until people can
  actually cast things. Talent-granted buffs (Kings, Divine Spirit,
  Trueshot Aura…) are marked with an orange * and can be muted with one
  checkbox — the game cannot reveal other players' talents, and Unbuffed
  is honest about that.
- **Per-buff targeting**: right-click a buff's group checkbox to choose
  which classes receive it — Intellect skips warriors and rogues by
  default (unless you want to level their weapon skill…).

## Everything in one window

`/unbuffed` opens the single configuration window: per buff, choose
tracking, bounce, in-combat/out-of-combat checking, and the warning time
(smart defaults from each buff's duration — a 2-minute shout warns at 10
seconds, a 30-minute buff at 3 minutes). Icons live in movable bars that
grow in the direction you choose — free-floating, or **attached to your
player frame and party frames** so they follow your layout automatically.
Preview modes and **dummy party frames** let you position everything
perfectly while solo.

Settings are **account-wide by default** — every character shares one
setup. Any character can switch to **its own separate settings** with one
checkbox, and **copy an existing setup** from the account or from any
other character to start from.

## Data & compatibility

- Runs on **Classic Era 1.15** (including Hardcore and Anniversary
  realms), **TBC Classic Anniversary 2.5** and **WoW Forever 1.60** from one
  codebase.
- On **WoW Forever** the icons are display only (no click-to-cast), so
  they always pack from the first position, even mid-fight. On Era / TBC
  `/unbuffed clicks off` turns clicking off.
- **WoW Forever hides most buffs from addons while you are in combat.**
  Unbuffed carries the last state it could read through the fight:
  countdowns keep running, buffs that run out still show up, weapon imbues
  and poisons stay live, your own recasts are noticed, and a buff that
  ends early (cancelled, dispelled) shows up at once. A buff somebody else
  casts on you mid-fight only clears its icon once combat ends.
- Fully locale-safe by design: buffs are identified by spell ID and
  matched via the client's own localized names — identical behavior on
  every client language.
- **Clicking works in combat** (Classic Era / TBC), because the click targets are real secure
  buttons, armed and parked over their icons *before* the fight — no
  hacks, no taint. They sit in a layer of their own so the icons
  themselves stay unprotected and keep updating mid-fight; the price is
  that icons hold their position for the duration of a fight instead of
  closing ranks. Two checkboxes (`Allow in combat: Buffing / Dismissing`)
  turn clicking off again for anyone who would rather not risk a misclick
  while tanking.
- No libraries, no minimap button.

## Limitations & Roadmap

- Party support today; **raid support is planned**.
- Consumable buffs (Well Fed, flasks) are on the list; shaman imbues and
  rogue poisons are tracked since v1.5.0 (sharpening/weight stones later).
- Whether another player *actually* learned a talent buff is not
  detectable — the orange * marking and the level gate are the honest
  best the Classic client allows.

Found a buff that misbehaves, a wrong duration or a missing pairing?
Please report it with your class and the buff — the data tables are
small and easy to fix.

---

Enjoying Unbuffed? You can support development on
[PayPal](https://paypal.me/adrianh91) — never expected, always
appreciated.
