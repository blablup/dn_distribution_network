# Ship Roles

Both roles only apply to ships that are **subordinated to a DC** (i.e. the DC
is set as their commander in the ship's Property menu).

---

## Assigning a Role

Right-click a ship that is subordinated to a DC and choose one of:

> **Custom Actions → Distribution Network → DN: Collector / Distributor**
> **Custom Actions → Distribution Network → DN: Surplus Trader**
> **Custom Actions → Distribution Network → DN: Remove role**

The role is stored in the network's role table and persisted to the save via
parallel flat lists on `player.entity`. It survives save/load **and** captain
changes (re-crewing does not drop it).

---

## Role Reference

| Role | Behaviour |
|---|---|
| **Collector / Distributor** | Internal logistics. Moves goods between your own stations following the [priority rules](priority-system.md). Sources and destinations include DCs, factories, mines, and build storage within the DC manager's jump range. |
| **Surplus Trader** | External trade. Sells DC surplus to NPC stations and buys wares the network needs from NPC sellers, within the DC manager's jump range. Prioritises NPC buyers paying above the average market price. |
| *None* | The ship is left alone — the mod creates no orders and does not interfere with existing ones. |

---

## Multi-Ware Trips

Once a primary trade is assigned to a ship the mod **greedily fills the remaining
cargo space** with up to 3 additional wares that:

- share the same source and destination station, **and**
- belong to the same transport class (solid / liquid / container).

The order queue is built in two phases:

1. **All buys at the source** — the ship docks once and loads everything.
2. **All sells at the destination** — the ship flies once and unloads everything.

This is the Galaxy Trader MK4 pattern. A gas freighter carrying Helium can also
pick up Methane and Hydrogen on the same trip instead of needing three separate runs.

---

## Idle Parking Mode

When a ship has no active trade order it returns to a waiting state. The
parking behaviour is configurable under *Settings → Extension Options →
Distribution Network → Ship park behaviour*:

| Mode | Effect |
|---|---|
| **Keep in DC sector** *(near — default)* | A ship outside the DC's sector flies back there but does **not** dock. A ship already in the sector stays where it is, also if docked. Fastest re-deployment, no traffic on the DC's pier. |
| **Dock at DC** *(docked)* | The ship docks at its commander DC and stays there until a new trade order is queued. Best for busy sectors or for visual / roleplay reasons. |

Both Collector/Distributor and Surplus Trader ships honour this setting.

### Active "go home" order

In addition to the default parking script, the Collector and Sell loops actively
queue a `MoveWait` (near mode) or `DockAt` (docked mode) order on idle ships
that are not already in the DC's sector.

This works around an X4 attention-system quirk where default orders sometimes
do not fire reliably for ships sitting alone in distant sectors. The explicit
order appears in the ship's command queue and is reliably honoured by the engine.

---

## Manager Range (Jump Radius)

The number of jumps a DC's ships are willing to travel is determined by the
DC station manager's **Management** skill. X4 stores skills as integers 0–15;
the mod maps them as follows:

```
max_jumps = max(1, skill / 3)
```

| Stars | Skill value | Max jumps |
|---|---|---|
| 0–1 ★ | 0–3 | 1 |
| 2 ★ | 6 | 2 |
| 3 ★ | 9 | 3 |
| 4 ★ | 12 | 4 |
| 5 ★ | 15 | 5 |

Both the Collector loop and the Surplus Trader loop respect this range — sources,
destinations, and NPC stations outside the manager's reach are skipped.

> **Note:** X4 NPC station-manager skill progresses slowly in vanilla. Trade orders
> created by this mod count towards station experience the same way vanilla auto-trade
> does, but expect hours to days of in-game time before a skill star is gained.
> Set debug level ≥ 2 to log the current Management skill every cycle so you can
> monitor progression.

---

## Default (Parking) Order

Both DN roles share a common idle order (`dn_collect`) that activates as the ship's
default. While docked or waiting, the ship stays available to be picked up by the
next Collector or Sell loop cycle.

The parking order is visible in the ship's command queue as **DN: Sammler/Verteiler**.
The top-priority entry is always the active trade leg (buy at source / deliver to
destination), which X4 prepends automatically in front of the parking order.

---

*Next: [Priority System](priority-system.md) — how the mod scores and picks trades.*
