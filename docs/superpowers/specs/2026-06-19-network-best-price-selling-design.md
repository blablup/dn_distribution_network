# Network-wide best-price selling (Design B)

**Date:** 2026-06-19
**Status:** Approved (pending spec review)
**Component:** `md/dn_core.xml` — surplus-sell + collect/demand + sync loops

---

## Problem

Surplus traders sell wares far below the best reachable price. Observed: medicine
(`medicalsupplies`) sold at **58 Cr** while buyers at **89 Cr** were within the
holding DC's own range and **88 Cr** buyers within ~2 jumps of other DCs.

Root cause — the sell-opportunity score (`md/dn_core.xml:2825`):

```
score = min(dc_sell_avail, npc_buy_avail) * price_bias / (dist + 1)
```

`price_bias` is clamped to **[0.5, 2.0]**, so price is only a weak nudge. Volume and
proximity dominate: a nearby high-volume buyer at 58 Cr outscores a buyer 1–2 jumps
out at 89 Cr.

Two further gaps:
- Each DC's sell loop only considers buyers in **its own** manager range
  (`max_jumps = max(1, managerSkill/3)`, `md/dn_core.xml:2690`). A buyer best reached
  from a *different* DC is never used, even when the holding DC has the surplus.
- The NPC scan runs **live every sell cycle (90 s) per DC** over hundreds of stations —
  expensive and redundant.

## Goal

Always sell network surplus at the best **price-after-distance**, routing goods to the
best-selling DC via the existing transport machinery, while:
- keeping surplus traders **station-bound** (honour each DC manager's max distance),
- never starving consumers (factories / build storage),
- never hauling more than the target buyer will actually take,
- caching the expensive work so per-cycle cost drops.

## Non-goals

- No second transport subsystem — reuse the collect / DC-balance loop.
- No arbitrary jump cap — distance is bounded economically (price gain per hop).
- No change to buy-side logic.

---

## Design

### Bounding rule (economic, per inter-DC hop)

A farther selling DC is preferred only when its price, **discounted per inter-DC
hop**, still beats the local price:

```
effPrice_B(A) = price_B * (1 - discount)^hops(A -> B)
relay A -> B  iff  effPrice_B(A) > localBest_A
```

- `discount` = `global.$dn_sell_relay_discount`, default **0.10f** (10 %/hop).
- **Local DC→NPC jumps do not count** — only inter-DC hops apply the discount. The
  DC→NPC distance stays a *local* tiebreaker when picking the buyer at the chosen DC.
- Symmetric discount + strict `>` ⇒ only the strictly-better direction attracts ⇒ no
  A⇄B thrashing. One target DC per (ware, source).

### New cached data

Built once per **sync cycle** (300 s), read by the collect (90 s) and sell (90 s) loops:

| Key | Value | Purpose |
|-----|-------|---------|
| `global.$dn_sell_best.{dc}.{ware}` | `table[$price=, $amount=, $npc=]` | Best NPC buyer reachable within that DC's manager range (price + live offer amount + station ref). |
| `global.$dn_sell_pull.{dc}.{ware}` | urgency `0..0.49` | Marks a DC as a profitable sell target so the collect loop migrates the ware to it. Capped at **0.49** so any real consumption demand (≥ 0.5) outranks it. |

Inter-DC hop distances reuse the existing `global.$dn_secdist` cache.

### Touchpoint 1 — Sync loop: build cache + decide relays

1. **Build `$dn_sell_best`.** For every NetTrade-configured ware and every DC, scan
   NPC buyers in range (`max_jumps` per manager skill) and store the best
   `{price, amount, npc}`. This is the one expensive scan, now amortised over 300 s.
2. **Decide sell-pulls** — only for wares whose **aggregate network fill ≥ `sell_pct`**
   (the existing surplus gate that protects consumers, `md/dn_core.xml:2766`). For each
   holding DC-A:
   - `localBest_A = $dn_sell_best.{A}.{ware}.$price`.
   - For each other DC-B: `effPrice_B = price_B * (1 - discount)^hops(A->B)`.
   - `target = argmax_B effPrice_B`; if `effPrice_target > localBest_A`, add a sell-pull
     at `target`: `pull = max(0, buyerAmount_target - stock_target)`, urgency scaled by
     how much `effPrice_target` beats `localBest_A` (clamped to ≤ 0.49).
   - Else: no pull — A sells locally.

   Cost: NPC scan `O(wares × DCs × NPCs)` once; relay decision `O(wares × DCs²)`
   (DCs ≈ 6 ⇒ trivial).

### Touchpoint 2 — Collect loop: move the goods (amount-capped)

The DC→DC balance decision adds `$dn_sell_pull.{dst}.{ware}` to the destination's
**effective demand**, weighted **below** real consumption demand (sell-pull ≤ 0.49 <
0.5 consumption). Two distinct quantities, computed locally inside the collect
decision (the station's real `cargo.target` is **never mutated** — it must stay clean
for aggregate-fill, UI, and auto-config):

- **urgency** (`$dn_sell_pull` value, ≤ 0.49) ranks the pull and lets it clear the
  fill-delta gate, the same way consumption demand does.
- **effective desired stock** `= consumptionTarget_B + sellPullAmount_B`, used only as
  the collect loop's local fill reference for this decision, where `sellPullAmount_B`
  is bounded by the cached buyer amount. This is what lets the loop pull past a DC that
  is already "full" by its consumption target alone.

The collect loop never migrates more than the outstanding pull, so a 5000-unit buyer
pulls at most ~5000 to B (a steady flow as the offer refills), never the holder's full
10000-unit surplus. Surplus beyond the best buyer's appetite stays at the holder and
sells via its own local buyer (partial relay).

### Touchpoint 3 — Sell loop: sell locally from cache

Replace the live per-cycle NPC rescan with a read of `$dn_sell_best.{dc}.{ware}`. The
chosen buyer is **re-validated with a live `find_buy_offer` at execution** to confirm
the real price and amount before the trade order is created. DC→NPC distance remains a
local tiebreaker only. A stale cache can therefore at worst pick a slightly suboptimal
target until the next refresh — it can never create a bad trade.

### Config / defaults

```xml
<set_value name="global.$dn_sell_relay_discount" exact="0.10f"/> <!-- per inter-DC hop -->
```

Sell-pull urgency cap `0.49` is a constant (keeps consumption demand ≥ 0.5 dominant).

---

## Safety properties

- **Consumers never starved:** sell-pull only fires above `sell_pct` aggregate fill and
  ranks below consumption demand.
- **No over-haul:** transport capped by the live buyer amount.
- **No thrashing:** symmetric per-hop discount + strict `>` + single target per source.
- **Revenue-positive by construction:** a farther DC is chosen only when its
  discounted price still beats local.
- **Cache-safe:** execution re-validates the offer; staleness only affects target
  choice, never trade correctness.

## Edge cases

- **No buyer in any range:** `$dn_sell_best` empty for that (dc, ware) → no sell, no pull.
- **Holder is already the best DC:** `localBest_A` wins → sells locally, no pull.
- **Buyer amount 0 / offer gone at execution:** live `find_buy_offer` returns null →
  skip (existing guard).
- **Ware below `sell_pct` aggregate:** no pull, no external sell (unchanged).
- **Best buyer amount < holder surplus:** partial relay; remainder sells locally.

## Test / verification (in-game, debug log)

- `[DN][INF][sell]` shows the chosen buyer price ≈ network best (e.g. medicine ≥ ~88 Cr,
  not 58 Cr).
- New `$dn_sell_pull` entries logged; goods observed migrating toward the best-sell DC.
- Transported amount per relay ≤ cached buyer amount.
- No oscillation of the same ware between two DCs across cycles.
- Sell-loop frame cost drops (no live NPC rescan).

## Affected code

- `md/dn_core.xml`
  - Config block (~line 55–74): add `$dn_sell_relay_discount`.
  - Sync loop (`DN_Do_Sync`): build `$dn_sell_best`, compute `$dn_sell_pull`.
  - Collect loop (`DN_Do_Collect`): honour `$dn_sell_pull` as capped, sub-consumption demand.
  - Sell loop (`DN_Do_Sell`, ~line 2690–2831): read cache instead of live scan; re-validate at execution.
- `CHANGELOG.md`, `TODO.md`: document + add verification item.
