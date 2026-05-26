# Configuration Reference

All settings are available under *Settings → Extension Options → Distribution Network*.

![Distribution Network settings menu](img/settings-menu.png)

---

## Intervals

| Setting | Default | Range | Description |
|---|---|---|---|
| **Sync interval** | 300 s | 30–3600 s | How often the Ware-Sync loop runs and copies Ref-DC settings to all DCs and templates. |
| **Collector / Sell interval** | 90 s | 10–600 s | How often the Collector loop (internal trade) and Sell loop (NPC trade) run and assign orders to idle ships. Both loops share this interval. |

Manual triggers for both loops are available via *Settings → Extension Options → Distribution Network → Run ware sync now* and *Run freighter loop now*.

---

## Fill Thresholds

| Setting | Default | Range | Description |
|---|---|---|---|
| **Min fill** | 20 % | 0–100 % | Every DC (normal and priority) is supplied to at least this fill level. Below this threshold a DC is in the *Low* priority stage and receives preferential supply. |
| **Max fill (Priority)** | 80 % | 0–100 % | Prio-DCs continue to receive supply up to this level. Normal DCs stop receiving supply at the same value but with lower score. |
| **DC ↔ DC minimum delta** | 10 % | 0–50 % | DC-to-DC transfers only occur when the fill-level difference between source and destination exceeds this value. Prevents wares from sloshing back and forth between DCs at similar fill levels. Factory → DC and Mine → DC are not affected by this setting. |

---

## Priority Weights

These settings control the [five-stage priority system](priority-system.md).

| Setting | Default | Range | Description |
|---|---|---|---|
| **Build-storage priority** | 90 | 0–200 | Flat priority score for trades to active build-storage tasks. No stage adjustments. |
| **Factory priority** | 65 | 0–200 | Base priority score for trades to player factories (resource wares). |
| **DC priority** | 40 | 0–200 | Base priority score for trades to Distribution Centers. |
| **Stage delta (δ)** | 30 | 0–100 | Per-stage adjustment value. Added/subtracted from the base priority depending on the destination's fill stage. See [Priority System](priority-system.md) for the full formula. |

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
| **Run in sync loop** | Off | When enabled, Auto-Configure re-runs on the Reference DC at the start of every Ware-Sync cycle. |

---

## Debug

| Setting | Default | Options | Description |
|---|---|---|---|
| **Debug level** | 0 | 0–3 | Controls the verbosity of log output written to `debuglog.log`. Level 2 logs the current Management skill of each DC manager every cycle. |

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
| Quantity | One-shot trade quantity override (0 = use automatic sizing) |

These values are persisted in `$dn_network_trade` on `player.entity`.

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
