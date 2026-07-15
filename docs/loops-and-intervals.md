# Loops & Intervals

The mod runs four background loops that each serve a distinct purpose.

---

## Loop Overview

| Loop | Default interval | What it does |
|---|---|---|
| **Monitor** | 60 s | Removes destroyed or sold DCs from the registry. Keeps the DC list clean without any manual action. |
| **Ware-Sync** | 300 s | Copies the Reference DC's per-ware settings (buy/sell limits, trade rules) to all other DCs. Limits are rescaled to each target's storage capacity. |
| **Collector** | 90 s | Assigns internal trade orders (DC ↔ DC, factory, mine, build-storage) to idle Collector/Distributor ships. |
| **Sell** | 90 s | Assigns NPC trade orders to idle Surplus Trader ships. Shares the same interval slider as the Collector loop. |

---

## Adjusting Intervals

Open *Settings → Extension Options → Distribution Network*:

- **Sync interval** slider — controls the Ware-Sync loop.
- **Collector / Sell interval** slider — controls both the Collector and Sell loops.

Changes take effect on the next loop cycle. The Monitor loop interval is fixed
at 60 seconds and is not configurable.

---

## Manual Triggers

You can trigger both loops immediately without waiting for the timer:

> *Settings → Extension Options → Distribution Network → Run ware sync now*
> *Settings → Extension Options → Distribution Network → Run freighter loop now*

These are useful after making changes to the Ref-DC or after assigning new ships,
so you don't have to wait for the next automatic cycle.

---

## Ware-Sync Detail

On each Ware-Sync cycle the loop:

1. Checks whether Auto-Configure is set to run in the sync loop; if so, runs it
   first on the Reference DC.
2. Raises a `DN.Sync` Lua event with the DC list and sync parameters written to
   the player blackboard.
3. `dn_sync.lua` reads the request and walks the Reference DC's trade wares.
4. For each ware on each target DC: calculates the rescaled buy and sell limits
   and writes them via `SetContainerBuyLimitOverride` / `SetContainerSellLimitOverride`.
5. Copies per-ware trade rules via `SetContainerTradeRule`.
6. If **managed prices (festpreise)** are enabled, sets each DC's local buy/sell
   price via `SetContainerWarePriceOverride`, and clears them again when the
   feature is switched off.

The cycle runs as a **multi-frame phase machine** — the work is spread across
several frames instead of one big burst, so large networks no longer cause a
micro-stutter. See [Internals](internals.md) for the full technical architecture
(phases, double-buffering, reach cache, and the known multi-frame trade-offs).

---

## Collector Loop Detail

On each Collector cycle the loop:

1. Iterates over all DCs and finds their idle Collector/Distributor ships.
2. For each idle ship: scans all reachable sources and destinations within the
   manager's jump range.
3. Scores each possible trade using the [priority formula](priority-system.md).
4. Assigns the highest-scoring trade to the ship.
5. Greedily adds up to 3 additional wares for the same source/destination
   (multi-ware trip, same transport class).
6. Queues a "go home" parking order for ships that are idle and out of sector.

## Sell Loop Detail

On each Sell cycle the loop:

1. Finds idle Surplus Trader ships subordinated to any DC.
2. Scans NPC stations within the manager's jump range for buy offers
   (surplus sale) and sell offers (network restocking).
3. Scores each opportunity with the price-bias formula.
4. Assigns the best-scoring trade.

---

*Next: [Internals](internals.md) — architecture, MD/Lua bridge, persistence.*
