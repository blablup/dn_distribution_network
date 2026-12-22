# Priority System

The Collector loop uses a **five-stage priority system** to decide which trade
to assign to an idle ship. This lets you tune how aggressively the network
responds to shortages at different destination types.

---

## Destination Types

| Type | Description |
|---|---|
| **Build storage** | Active build tasks at any player station or HQ research queue |
| **Factory** | Player factories consuming a ware as a resource |
| **DC (normal)** | Standard Distribution Centers |
| **DC (Priority)** | Prio-DCs — wharfs, shipyards, HQ |

---

## Base Priorities

Each destination type has an independent **base priority** value, configurable
in the settings:

| Setting | Default | Range |
|---|---|---|
| Build-storage priority | 100 | 50–200 |
| Factory priority | 45 | 10–100 |
| DC priority | 40 | 10–100 |

Build storage uses a **flat** priority (no stages). Factories and DCs use
the five-stage system described below.

---

## Five-Stage Formula

A common **stage delta (δ)** adjusts the base priority up or down depending on
how full the destination currently is:

```
priority = base + (2 - stage_index) * delta
```

| Stage | Index | Adjustment | Condition |
|---|---|---|---|
| Critical | 0 | base + 2·δ | Destination very low |
| Low | 1 | base + δ | Destination below minimum fill |
| Normal | 2 | base | Destination at normal level |
| Good | 3 | base − δ | Destination above mid-point |
| Almost full | 4 | base − 2·δ | Destination near maximum fill |

---

## Stage Thresholds by Destination

### Factory (resource wares)

| Fill level | Stage |
|---|---|
| < 10 % of buffer | Critical |
| 10 %–30 % | Low |
| 30 %–60 % | Normal |
| 60 %–80 % | Good |
| ≥ 80 % | Almost full |

Negative priorities are dropped — the mod will not create a trade order
for a factory that is already well-stocked.

### DC (normal)

| Fill level | Stage |
|---|---|
| < Min fill / 2 | Critical |
| Min fill / 2 – Min fill | Low |
| Min fill – midpoint | Normal → **skipped if the source is a DC** |
| midpoint – Max fill (Priority) | Good → skipped if the source is a DC |
| ≥ Max fill (Priority) | Almost full → skipped |

Factories and mines fill normal DCs up to **Max fill** (default 80 %). Other DCs supply
them only up to **Min fill** (default 20 %), so wares do not circulate in the network.

### DC (Priority / Prio-DC)

Same stage boundaries as normal DCs but skipped only once fill reaches
**Max fill (Priority)** (default 80 %).

---

## Fill Thresholds Summary

| Boundary | Value | Controlled by |
|---|---|---|
| Low → Normal for DCs | **Min fill** | Global setting (default 20 %) |
| Good → Almost full for DCs | **Max fill (Priority)** | Global setting (default 80 %) |
| DC ↔ DC minimum delta | 10 % | Global setting |

---

## Final Score Formula

After the priority is calculated, a **distance penalty** and **random jitter**
are applied to produce the final selection score:

```
score = priority / (jumps + 1) + jitter
```

- **Distance:** Closer destinations win for equal priority.
- **Jitter:** A random value between 0 and 0.999 is added. This spreads the
  workload evenly across wares instead of always picking the first ware with
  a given priority. Ties are broken randomly.

Surplus Traders pick the buyer with the highest **unit price** in range and rank the
wares by possible revenue:

```
sell score = unit_price * min(src_qty, dst_qty)
buy score  = min(src_qty, dst_qty) * clamp(avg_price / seller_price, 0.5, 2.0) / (dist + 1)
```

---

## Worked Example

Settings: *Build-storage 100, Factory 45, DC 40, Stage delta 20* (defaults)

| Situation | Calculation | Score |
|---|---|---|
| Build-storage trade | flat 100 | **100** |
| Factory at 5 % silicon (Critical) | 45 + 2·20 | **85** |
| Factory at 20 % silicon (Low) | 45 + 20 | **65** |
| Factory at 50 % silicon (Normal) | 45 + 0 | **45** |
| Prio-DC at 10 % fill (Low) | 40 + 20 | **60** |
| Prio-DC at 60 % fill (Good) | 40 − 20 | **20** |
| Normal DC at 15 % fill (Low) | 40 + 20 | **60** |
| Normal DC at 25 % fill, from a factory (Normal) | 40 + 0 | **40** |
| Normal DC at 25 % fill, from another DC (Normal) | skipped | — |

---

*Next: [Auto-Configure](auto-configure.md) — let the mod set up your Reference DC automatically.*
