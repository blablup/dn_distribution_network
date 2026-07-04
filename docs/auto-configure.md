# Auto-Configure

Auto-Configure analyses your current economy and automatically sets up the
Reference DC's trade settings — which wares to carry, how much storage to
allocate to each, and which buy/sell limits to use.

---

## How to Trigger It

Right-click your **Reference DC** and choose:

> **Custom Actions → Distribution Network → DN: Apply Auto-Configure**

You can also enable **Continuous mode** (see below) so that Auto-Configure
re-runs automatically at the start of every Ware-Sync cycle.

---

## What it Does

1. **Economy scan** — walks every player station and build-storage in the galaxy
   and counts how many stations *produce* each ware versus how many *consume* it.
   Active `buildtasks` (build storage and HQ research queues) are explicitly
   included so wares needed for ongoing builds are part of the analysis.

2. **Ware set selection** — depending on the *Ware selection* mode setting,
   additional wares from the X4 ware database may be added on top of the
   economy scan results.

3. **Weight calculation** — for every ware in the resulting set:
   ```
   weight = (1 + prod_count * 2) * (has_consumer ? demand_factor : 1)
   ```
   Production scales the base weight; wares that have their **own consumer** in your
   economy get `demand_factor`× as much reserved storage as an equally-produced ware
   without one (default `demand_factor = 2`). Wares from non-economy sources (drones,
   build parts) start with `prod=0, cons=0` and get the base weight of 1.

4. **Storage allocation** — wares are grouped by transport type (solid / liquid /
   container) and the DC's storage is allocated proportionally to weight.
   Each individual ware is **capped** at a configurable percentage of its
   transport group's total volume (default: 15 %) so no single ware can
   monopolise the warehouse.

5. **Limit assignment** — every ware the economy touches as **producer or
   consumer** (`prod>0` or `cons>0`) gets its full weight-based allocation; this
   includes **surplus products** (`prod>0, cons==0`), which are the network's main
   cargo. Every ware additionally gets a **minimum floor** of roughly one S-freighter
   load (`Min per ware`, default 5 000 m³), but only as far as the transport group
   still has room (the floor is capped to the per-ware cap). Final per-ware target =
   `max(weight allocation, min-floor, current stock + 2 %, 1)`. Buy-limit = stock
   allocation, sell-limit = 0 (internal distribution only). The normal Ware-Sync then
   propagates these settings to all other DCs, rescaled to each DC's storage capacity.

6. **Cleanup** — any ware currently on the DC's trade list that is no longer
   in the new target set is removed. Switching from *All wares* back to
   *Economy only* therefore prunes previously added wares on the next run.

---

## Ware Selection Modes

Set the mode under *Settings → Extension Options → Distribution Network →
Ware selection*:

| Mode | Wares included |
|---|---|
| **Economy only** | Only wares your own stations actually produce or consume, plus everything required by active `buildtasks` (build storage / HQ research). No tag-based extras. |
| **Economy + drones** *(default)* | The Economy-only set plus all wares tagged `drone` — so stations losing drones get restocked automatically. |
| **Economy + drones + build parts** | Economy + drones + all wares tagged `buildsupply` (claytronics, hull parts, engine parts, plasma conductors, …). Pre-stocks build components even before any active build task is queued. |
| **All wares** | Everything `C.GetWares("")` returns, minus engine-internal categories (`missiononly`, `noplayerblueprint`, `buildmodule`, `ship`, `inventory`). Use this for one large universal warehouse. |

---

## Storage Allocation Notes

### Why buy-limits instead of stock-limit overrides?

X4 keeps `SetContainerStockLimitOverride` behind a sandbox barrier when called
from MD-event Lua handlers. Rather than reserving a hard storage slice per ware,
the mod uses the ware's **buy-limit** as the effective stock target. X4's
automatic cargo allocator then assigns physical storage proportionally to those
limits.

### Per-type caps

The *Max share per ware* cap (default 15 %) applies to **container** wares.
For solid and liquid transport types a fixed cap is used instead
(solid: 50 %, liquid: 60 %) because warehouses storing only a few solid or
liquid wares would otherwise never reach 100 % utilisation.

---

## Continuous Mode

Enable *Settings → Extension Options → Distribution Network → Auto-Configure →
Run in sync loop* to have Auto-Configure re-run automatically at the start of
every Ware-Sync cycle.

This is useful while your economy is still growing — new mines and factories
are picked up without any manual action.

---

## Configuration Options

| Setting | Default | Description |
|---|---|---|
| Ware selection | Economy + drones | Which wares to include (see table above) |
| Max share per ware | 15 % | Upper cap on any single ware's share of its transport group |
| Min per ware | 5 000 m³ | Lower floor (~1 S-freighter load) per ware, applied only where the transport group still has room |
| Demand reserve factor | 200 % | How much more storage a ware **with** its own consumer gets vs an equally-produced ware **without** one (200 % = twice as much) |
| Run in sync loop | Off | Re-run Auto-Configure on every Ware-Sync cycle |

---

*Templates for non-DC stations have moved to the standalone `station_templates` mod.*
