# Configuration Reference

All settings are available under *Settings → Extension Options → Distribution Network*.

![Distribution Network settings menu](img/settings-menu.png)

---

## Intervals

| Setting | Default | Range | Description |
|---|---|---|---|
| **Sync interval** | 300 s | 60–1800 s | How often the Ware-Sync loop runs and copies Ref-DC settings to all DCs. |
| **Collector / Sell interval** | 90 s | 30–600 s | How often the Collector loop (internal trade) and Sell loop (NPC trade) run and assign orders to idle ships. Both loops share this interval. |
| **NetTrade NPC rule loop** | 60 s | 30–600 s | How often the dedicated trade-rule loop runs. It does nothing but flip each Network-Trade ware's per-ware trade rule between *No restrictions* (NPCs may trade) and *Do not trade with others* (own freighters only), per DC, based on current stock vs. the configured threshold. |

Manual triggers for the sync/freighter loops are available via *Settings → Extension Options → Distribution Network → Run ware sync now* and *Run freighter loop now*.

### NetTrade NPC access buffer (S / M / L)

NPC trade is not opened/closed exactly at the configured threshold but at **threshold ± a buffer**, so that your own freighters always get first pick and a single NPC trade cannot immediately undercut the threshold. The buffer is a fixed cargo volume, chosen to roughly match the **average cargo of one transporter** of the corresponding ship class:

| Buffer | Volume | Matches |
|---|---|---|
| **S** | 2 000 m³ | average S transporter load |
| **M** (default) | 10 000 m³ | average M transporter load |
| **L** | 30 000 m³ | average L transporter load |

- **Selling to NPCs** opens only once a DC holds `sell-threshold + buffer` of a ware (in units, derived from the buffer m³ ÷ ware volume); it closes again as soon as the stock drops below that value (no hysteresis). The buffer protects a low-capacity DC from being bought empty by a single NPC trade.
- **Buying from NPCs** has **no buffer**: NPC buying is gated off immediately once the buy target is reached. (A single inbound freighter may briefly overshoot, but the rule closes as soon as the threshold is crossed.)
- **Planned transfers already registered** (X4 ware reservations) are included in the calculation: outgoing reservations lower the effective stock for the sell decision, incoming reservations raise it for the buy decision.
- The buffer applies to the **sell side only**, and to the **percentage thresholds** (sell-from / buy-until fill). **One-time buy/sell orders are *not* handled by this loop** — they are fulfilled exclusively by your own Surplus Traders and do **not** open NPC trade access.

---

## Fill Thresholds

| Setting | Default | Range | Description |
|---|---|---|---|
| **Min fill** | 20 % | 0–50 % | Every DC is supplied up to this fill level first. Transfers from other DCs to a normal DC stop here. Below this threshold a DC is in the *Low* priority stage and receives preferential supply. |
| **Max fill (Priority)** | 80 % | 50–100 % | Factories and mines fill every DC up to this level, with falling priority. Only Prio-DCs are also filled from other DCs up to here. |
| **DC ↔ DC minimum delta** | 10 % | 0–50 % | DC-to-DC transfers only occur when the fill-level difference between source and destination exceeds this value. Prevents wares from sloshing back and forth between DCs at similar fill levels. Factory → DC and Mine → DC are not affected by this setting. |

---

## Priority Weights

These settings control the [five-stage priority system](priority-system.md).

| Setting | Default | Range | Description |
|---|---|---|---|
| **Build-storage priority** | 100 | 50–200 | Flat priority score for trades to active build-storage tasks. No stage adjustments. |
| **Factory priority** | 45 | 10–100 | Base priority score for trades to player factories (resource wares). |
| **DC priority** | 40 | 10–100 | Base priority score for trades to Distribution Centers. |
| **Stage delta (δ)** | 20 | 5–50 | Per-stage adjustment value. Added/subtracted from the base priority depending on the destination's fill stage. See [Priority System](priority-system.md) for the full formula. |
| **Priority boost duration** | 30 min | 5–120 min | How long a manual right-click priority boost stays active before it auto-resets. |

---

## Temporary Priority Boost (right-click)

Right-click a **build storage** or **factory** → *Distribution Network →
**DN: Boost priority temporarily***. While active, the destination's Collector
priority gains a flat **+20** (`$dn_prio_boost_amount`), so the network routes more
wares there — useful to rush-supply a specific build storage while a module is queued.

- Auto-expires after the configured *Priority boost duration* (default 30 min); the
  expiry timestamp survives save/load.
- Clear it early via *DN: Clear priority boost* (shown while a boost is active).
- The action also appears on **dock-less build storages**, and is intentionally hidden
  on DCs (which are network sources, not delivery targets).

---

## Ship Park Behaviour

| Setting | Options | Description |
|---|---|---|
| **Park mode** | Keep in DC sector *(near)* / Dock at DC *(docked)* | Controls where idle ships wait between trade orders. *Near*: ship returns to the DC's sector but does not dock (fastest re-deployment). *Docked*: ship docks at its commander DC (cleaner visuals, no sector traffic). |

---

## Auto-Configure

| Setting | Default | Description |
|---|---|---|
| **Ware selection** | Economy + drones | Which wares Auto-Configure includes. See [Auto-Configure → Ware Selection Modes](auto-configure.md#ware-selection-modes). |
| **Max share per ware** | 15 % | Upper cap on any single ware's share of its container transport group's total volume. |

Continuous mode is switched on the Reference DC itself (right-click), see
[Auto-Configure](auto-configure.md#how-to-trigger-it).

---

## Debug

| Setting | Default | Options | Description |
|---|---|---|---|
| **Debug level** | 2 | 0–3 | Controls the verbosity of log output written to `debuglog.log`. Level 2 logs the current Management skill of each DC manager every cycle. |

---

## Network Trade (Station Info Tab)

The *Network Trade* tab is accessible in the Station Info panel for any player
station. It shows per-ware buy/sell thresholds based on network fill percentage
and one-shot trade quantities.

![Network Trade tab in the Station Info panel](img/network-trade-tab.png)

| Column | Description |
|---|---|
| Ware | Ware name and icon |
| Sell threshold | Network fill % above which the Surplus Trader will sell this ware to NPCs |
| Buy threshold | Network fill % below which the Surplus Trader will buy this ware from NPCs |
| Quantity | One-shot trade quantity (0 = off) |

These values are persisted in `$dn_network_trade` on `player.entity`.

### Sell threshold vs. Min-Fill (precedence)

Two thresholds interact when a Surplus Trader decides whether a DC may sell a
ware externally:

- **Configured sell threshold** (`sell_pct`, per ware in the Network Trade tab) —
  the authoritative target. If you set "sell down to 1–20 %", that value wins.
- **Min-Fill** (global setting, default 20 %) — a *safety default* that prevents
  a DC from accidentally being sold empty when no lower sell threshold is set.

Rules:

1. **A configured sell threshold counts.** The effective local floor a DC must
   stay above is `min(Min-Fill, sell_pct)`. So an explicitly configured
   `sell_pct` *below* Min-Fill is honoured — the network will sell down to that
   percentage. Min-Fill never blocks selling down to the value you configured.
2. **Min-Fill protects by default.** Where no lower `sell_pct` applies, Min-Fill
   is the floor, so stock is not drained below it by accident. For the *"sell to
   all"* vanilla trade rule synced to DCs, the per-ware sell limit is floored at
   Min-Fill unless you set an explicit per-ware sell limit on the Reference DC
   (an explicit limit always counts as-is and is never raised to Min-Fill).
3. **One-shot sales ignore the threshold entirely.** A configured one-shot sell
   quantity sells the ware down as far as needed (even to 0) so a ware can be
   sold off completely if desired. This exemption lasts **only until the
   configured one-shot quantity has been sold**; afterwards the normal
   threshold/Min-Fill rules apply again.

> Buying uses only the global (network-wide) buy threshold; there is no local
> minimum-stock condition on the buy side.

---

## Managed Prices (DC trade prices)

| Setting | Default | Description |
|---|---|---|
| **Manage DC prices centrally** | Off | When on, the mod sets each DC's per-ware buy/sell price so the DCs become the best trade partners in their region. |
| **Price margin** | 5 % | The ± fraction applied to the reference price (see *Pricing strategy*). |
| **Pricing strategy** | Attract trade | Which reference price each side uses (see below). |
| **Sell boost (DC)** | 8 | Collector tie-breaker. While building the price list the scan also records, per sell-ware, the DC nearest the most expensive reachable NPC buyer (`$dn_best_sell_dc`). In the Collector phase that DC gets this flat extra priority so surplus drifts toward where the ware sells best. Kept below the demand boost (max 50) and below the stage delta (20) — it never overrides fill/demand priorities, only breaks ties. Set to 0 to disable. Only active when *Manage DC prices centrally* is on. |

How it works (runs inside the **Ware-Sync** loop, ~every 300 s):

1. Builds the set of NPC stations reachable from any DC (per-DC manager jump range).
2. **Only for wares configured in the Network Trade tab** (`sell_pct`, `buy_pct`, or a
   one-shot quantity > 0) — for performance, unconfigured wares are skipped entirely.
3. For each such ware it finds the **cheapest NPC seller** and the **most expensive
   NPC buyer** in range. Which of those becomes the reference for each side depends on
   the **Pricing strategy** (the network-wide price per ware is uniform across all DCs):

   | Strategy | DC **sell** price | DC **buy** price | Effect |
   |---|---|---|---|
   | **Attract NPC trade** (default) | `cheapest_seller × (1 − margin)` | `most_expensive_buyer × (1 + margin)` | DC is the best counterparty → NPCs and own traders favour it. Trade *volume*, not margin. |
   | **Highest profit per unit** | `most_expensive_buyer × (1 − margin)` | `cheapest_seller × (1 + margin)` | Sell near the top buyer price, buy near the cheapest seller → max profit per unit, but NPCs come less on their own. |
   | **Mixed** | `cheapest_seller × (1 − margin)` | `cheapest_seller × (1 + margin)` | Sells stay attractive (passive sales still happen); buys are cheap instead of a premium. |

   - All prices are clamped to the ware's allowed min/max price.
   - If the preferred reference is missing (e.g. no NPC buyer in range), it falls back to
     the other reference so a price can still be set.
4. Applied to every DC via `SetContainerWarePriceOverride`.

> **Why the trade-off exists:** to *attract* NPC trade you must offer NPCs a good deal
> (worse margin for you); to *maximise* your per-unit margin you offer a worse deal (NPCs
> come less). *Attract NPC trade* optimises flow, *Highest profit per unit* optimises profit, *Mixed*
> keeps passive sales while not overpaying on buys. Note the **Sell boost** tie-breaker
> and the Surplus-Trader price bias always route the *active* selling channel toward the
> highest-paying NPC buyer regardless of strategy.

> **Note:** For NPCs to actually route to a DC, that ware must be tradeable with others
> on the DC (i.e. not blocked by the *"do not trade with others"* station rule). With
> that rule active, the managed prices still influence the mod's own traders but not
> external NPC routing. Turning the feature off removes the prices the mod has set
> (on the next sync); prices you set manually are kept.

### Per-DC override: *Local prices (own range only)*

By default every DC gets the **network-wide** managed price for a ware — computed from
the cheapest seller / most expensive buyer reachable from *any* DC (the union). A DC sitting
far from the price-setting region therefore inherits a price that may not match its own
local market.

To opt a single DC out, right-click it → **Distribution Network** →
**DN: Local prices (own range only)** (toggle; the action shows *…OFF* when already active).
A flagged DC computes its buy/sell prices from **only its own reachable NPC stations**
(its own manager jump range), using the same global *Pricing strategy* and *Price margin*.

- **No fallback to the network price:** if a ware has no NPC seller/buyer within the DC's
  own range, that side gets no override on that DC (a price set earlier by the mod is
  removed).
- The flag is stored per DC and survives save/load and manager changes.
- Only effective while *Manage DC prices centrally* is on globally (the action is greyed out otherwise).
- Computed inside the Ware-Sync loop, same cadence as the network prices.

---

## Status Sub-Menu

The *Status* sub-menu (accessible via the main DN options menu) shows a live
summary of network health:

- Idle vs. total Collectors and Surplus Traders per DC.
- Average fill level per DC.
- A network-total summary row.

![DN Status sub-menu](img/status-submenu.png)

---

*Next: [Loops & Intervals](loops-and-intervals.md) — background loop details.*
