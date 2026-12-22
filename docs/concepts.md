# Core Concepts

---

## Distribution Center (DC)

A **Distribution Center** is any player station you mark via the interact menu.
DCs participate in the ware-sync system and can have ships assigned to them
with [Collector/Distributor or Surplus Trader](ship-roles.md) roles.

When a station is marked as a DC the mod automatically sets its global trade rule
to *"Do not trade with others"*. This keeps NPC traders away and reserves
trade capacity for your own fleet.

> **Note:** If you un-mark a station as a DC, the mod does **not** reset this
> trade rule or the trade limits. Fixed prices and rules opened for NPCs by the mod
> are removed. You must re-enable NPC trading manually in the station UI if you
> want it back.

---

## Reference DC (Ref-DC)

The **Reference DC** is the single station that holds the *master* trade settings
for your entire network. On every Ware-Sync cycle its storage allocation is copied to
every other DC, **rescaled** to the storage capacity. Buy/sell switches, limits and the
trade rule are copied only for wares with their own per-ware trade rule; all other wares
are managed by the mod (see [Getting Started](getting-started.md)).

- Setting a station as Ref-DC automatically marks it as a DC as well.
- There can only be one Ref-DC at a time.
- The Ref-DC is the only station you need to configure manually — all other DCs
  follow its settings automatically.

### How rescaling works

If your Ref-DC allocates 20 % of its container storage to Hull Parts,
every other DC will also allocate 20 % of *its own* container storage to
Hull Parts — regardless of whether the DC is larger or smaller than the Ref-DC.

---

## Priority DC / Wharf (Prio-DC)

A **Priority DC** is a DC that should be kept *fuller* than ordinary DCs.
Typical candidates are wharfs, shipyards, and your HQ — stations that depend
on a high stockpile to function efficiently.

Two fill thresholds (configurable in the global settings) control the behaviour:

| Threshold | Default | Effect |
|---|---|---|
| **Min fill** | 20 % | Every DC is topped up to this level first; transfers from other DCs to a normal DC stop here |
| **Max fill (Priority)** | 80 % | Factories and mines fill every DC up to this level; Prio-DCs are also filled from other DCs |

See the [Priority System](priority-system.md) for the full formula.

---

## DC ↔ DC Minimum Delta

To prevent wares from constantly sloshing back and forth between DCs that hover
around similar fill levels, DC-to-DC transfers only occur when the **fill-level
difference exceeds a configurable threshold** (default: 10 %).

- This threshold applies **only** to DC ↔ DC transfers.
- Factory → DC and Mine → DC transfers are unaffected — any positive delta
  still triggers a transfer.

---

## The Ware-Sync cycle

On every sync cycle (default: every 300 seconds) the mod:

1. Reads all per-ware settings from the Ref-DC via Lua FFI.
2. For each other DC: calculates rescaled buy/sell limits based on the DC's
   storage capacity.
3. Writes the rescaled settings to each DC via Lua FFI.

See [Loops & Intervals](loops-and-intervals.md) for timing details and
[Internals](internals.md) for the technical architecture.

---

> **Templates moved out.** Syncing trade settings between similar non-DC
> stations (e.g. several mining outposts) is now handled by the standalone
> `station_templates` mod. It also migrates any templates set up with an
> earlier Distribution Network version.

---

*Next: [Ship Roles](ship-roles.md) — Collector/Distributor, Surplus Trader, parking modes.*
