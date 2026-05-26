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

| Setting | Default | Typical range |
|---|---|---|
| Build-storage priority | 90 | 0–200 |
| Factory priority | 65 | 0–200 |
| DC priority | 40 | 0–200 |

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
| Min fill – midpoint | Normal → **skipped** |
| midpoint – Max fill (Priority) | Good → skipped |
| ≥ Max fill (Priority) | Almost full → skipped |

Normal DCs are skipped once their fill level reaches **Min fill** (default 20 %).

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

For Surplus Trader orders a **price bias** is applied instead of the distance
penalty alone:

```
score = min(src_qty, dst_qty) * clamp(buyer_price / avg_price, 0.5, 2.0) / (dist + 1)
```

NPC buyers paying above the average market price receive up to a 2× score boost.

---

## Worked Example

Settings: *Build-storage 90, Factory 65, DC 40, Stage delta 30*

| Situation | Calculation | Score |
|---|---|---|
| Build-storage trade | flat 90 | **90** |
| Factory at 5 % silicon (Critical) | 65 + 2·30 | **125** — beats build-storage |
| Factory at 20 % silicon (Low) | 65 + 30 | **95** |
| Factory at 50 % silicon (Normal) | 65 + 0 | **65** |
| Prio-DC at 10 % fill (Low) | 40 + 30 | **70** |
| Prio-DC at 60 % fill (Good) | 40 − 30 | **10** |
| Normal DC at 15 % fill (Low) | 40 + 30 | **70** |
| Normal DC at 25 % fill (Normal) | skipped | — |

---

*Next: [Auto-Configure](auto-configure.md) — let the mod set up your Reference DC automatically.*
