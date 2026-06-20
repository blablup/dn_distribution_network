# Network-wide best-price buying (part A)

**Date:** 2026-06-20
**Status:** Approved
**Component:** `md/dn_core.xml` — surplus-trader buy phase + sync-loop cache

---

## Problem

Surplus traders buy wares far above the cheapest reachable price. Observed:
field coils (`fieldcoils`) bought at **395 Cr** (DC *Erzgürtel*) and **554 Cr**
(DC *Großes Riff*) while an Argon station offered them at **350 Cr** and several
build storages cheaper still. A 350-vs-554 spread should never occur.

Root cause — the buy-opportunity score (`md/dn_core.xml:3226`):

```
$bscore = min(npc_sell_avail, spl_buy_avail) / (total_dist + 1)
```

**Price is not in the buy score at all.** The trader picks the seller with the
most volume / shortest distance and pays whatever it costs. (The sell side at
least had a weak `price_bias`; the buy side has nothing.)

Two further gaps mirror the sell side:
- Each surplus trader is bound to **one** DC and only scans NPC sellers in *that*
  DC's manager range (`max_jumps = max(1, managerSkill/3)`). A cheaper seller
  reachable from a *different* DC is never seen — so *Großes Riff* paid 554
  because that was the cheapest **in its own range**, blind to the 350 seller in
  *Erzgürtel*'s range.
- The NPC sell-offer scan runs live every buy cycle per DC — expensive and
  redundant.

## Goal

Always buy network demand at the best **price-after-relay**, concentrating
sourcing at whichever DC sits near the cheapest seller and letting the existing
collect loop distribute it, while:
- keeping surplus traders **station-bound** (honour each DC manager's max distance),
- never starving consumers (a DC that is the only / cheapest source still buys),
- caching the expensive scan so per-cycle cost drops.

## Non-goals

- **Part B (deferred):** demand-scaled *parallel* sourcing — accepting a pricier
  second buyer when the network is starved so wares enter at multiple points and
  distribute faster. Its own spec later.
- No second transport subsystem — reuse the collect / DC-balance loop.
- No arbitrary jump cap — distance is bounded economically (price markup per hop).
- No change to sell-side logic; no NPC buy delivered to non-DC stations
  (factories / build storage stay fed by the collect loop — staging stays at DCs
  to avoid the Egosoft "deliver to non-DC with 'don't trade with others'" bug).

---

## Design

### Bounding rule (economic, per inter-DC hop)

Sourcing a ware at a *different* DC-B and relaying it here is worth it only when
B's price, **marked up per inter-DC hop**, still beats the local cheapest:

```
source remote at B, relay to here   iff   price_B * (1 + discount)^hops(B -> here) < localPrice
```

- `discount` = `global.$dn_sell_relay_discount` (the network's per-hop relay
  cost; default 0.10f = 10 %/hop). Reused for both directions — sell discounts
  the destination price, buy marks up the source price.
- **Local DC→NPC jumps do not count** — only inter-DC hops apply the markup. The
  DC→NPC distance stays a local tiebreaker when picking the seller at a DC.
- Strict `<` ⇒ a DC suppresses its local buy only for a *strictly* cheaper
  connected source ⇒ no oscillation, and a DC that is the cheapest/only source
  always buys.

### New cached data

Built once per **sync cycle** (~300 s) in the **same scan pass** that already
builds `$dn_sell_best` (DRY), read by the buy phase (~90 s):

| Key | Value | Purpose |
|-----|-------|---------|
| `global.$dn_buy_best.{dc}.{ware}` | `table[$price=, $amount=, $npc=]` | Cheapest NPC seller reachable within that DC's manager range (price + live offer amount + station ref). |

Gated to NetTrade-configured wares with `buy_pct > 0`. Inter-DC hop distances
reuse the existing `global.$dn_secdist` cache. Log:
`[DN][INF][buycache] cheapest-seller Cache gebaut: N Waren x M DCs`.

### Touchpoint 1 — Sync loop: build `$dn_buy_best`

In the existing `$dn_sell_best` build loop (per DC, per in-range NPC, per ware),
add a `find_sell_offer seller="$npc" wares="$w"` and keep the **minimum** price
seen, storing `{price, amount, npc}`. One extra offer lookup per (DC, NPC, ware)
that is already being visited — no new outer iteration.

### Touchpoint 2 — Buy phase: suppress over-priced local buys

In `DN_Do_Sell`'s BUY-PHASE, after a candidate NPC seller passes the existing
guards and before the buy-opp is appended (`md/dn_core.xml:~3223`):

1. `localPrice = $npc_sell.price`.
2. For every other DC-B (`B != thisDC`) with `global.$dn_buy_best.{B}.{ware}`:
   - `h = hops(B -> thisDC)` from `$dn_secdist`; **skip B if not connected**
     (no `$dn_secdist` entry).
   - `effB = price_B * (1 + discount)^h`.
   - track `minEff = min(minEff, effB)`.
3. If a connected B was found **and** `minEff < localPrice` (strict): **skip**
   this buy-opp (do not append). Log `[DN][INF][buy] SUPPRESS <ware> @<thisDC>:
   lokal <localPrice> > netz <minEff> @<DC-B>`.
4. Otherwise append the buy-opp as today.

The cheaper DC-B keeps buying because the buy gate is **network-aggregate**
(`$ntb_net_fill` across all DCs, `md/dn_core.xml:3186-3198`) — it over-buys
relative to its own target while the network is under-filled, and the collect
loop relays the surplus to the suppressed DC by fill rebalancing. No explicit
buy-pull table is needed.

### Touchpoint 3 — Buy score: prefer the cheaper local seller

Add a price preference to `$bscore` (`md/dn_core.xml:3226`) so that, among the
non-suppressed sellers in a DC's own range, the cheapest wins. Mirror the
sell-side `price_bias` shape (clamped multiplier) rather than inventing a new
curve, keeping volume and distance as the secondary terms.

### Config / defaults

None new. Reuses `global.$dn_sell_relay_discount` (default 0.10f) as the per-hop
relay cost for both buying and selling.

---

## Safety properties

- **Consumers never starved:** suppression fires only when a *strictly cheaper,
  connected, relay-bounded* source exists; a DC that is the only/cheapest source
  always buys. Needy DCs are filled by the collect loop as today.
- **No thrashing:** strict `<` + symmetric per-hop markup.
- **Cost-positive by construction:** a remote source is preferred only when its
  marked-up price still beats local.
- **Cache-safe:** the buy phase already does a live `find_sell_offer` at
  execution; a stale `$dn_buy_best` can at worst mis-suppress (delay), never
  create a bad trade.

## Edge cases

- **No other DC sells the ware:** no connected B → no suppression → buy locally.
- **This DC is the cheapest source:** `minEff >= localPrice` → buy locally.
- **Cheaper source not connected** (`$dn_secdist` missing): B ignored → buy
  locally (cannot relay anyway).
- **Ware at/above `buy_pct` aggregate fill:** existing gate already blocks the
  buy (unchanged).
- **Offer gone at execution:** live `find_sell_offer` returns null → skip
  (existing guard).

## Test / verification (in-game, debug log)

- `[DN][INF][buycache]` builds each sync cycle (N wares x M DCs).
- `[DN][INF][buy] SUPPRESS …` appears for the DC that *would* have over-paid
  (e.g. *Großes Riff* at 554 when *Erzgürtel* can source at ~350).
- Field coils observed bought near ~350 Cr, not 395 / 554; goods reach
  *Großes Riff* via the collect loop instead of a 554 local buy.
- No oscillation of which DC sources a ware across cycles.
- Buy-loop frame cost unchanged or lower (cache scan amortised over 300 s).

## Affected code

- `md/dn_core.xml`
  - Sync loop (`DN_Do_Sync`, `$dn_sell_best` build pass): also build `$dn_buy_best`.
  - Buy phase (`DN_Do_Sell` BUY-PHASE, ~3204-3232): add suppression check before
    appending a buy-opp; add price preference to `$bscore`.
- `CHANGELOG.md`, `TODO.md`: document + add verification item.
