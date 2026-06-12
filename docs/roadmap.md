# Roadmap

Planned features and completed milestones. Open verifications and known bugs are
tracked in the [TODO](../TODO.md); released changes in the
[Changelog](../CHANGELOG.md).

---

## Planned Features

- [ ] **Build-storage donor list** — allow a Prio-DC to temporarily serve a named
  build storage at higher priority while a specific module is queued.

- [ ] **Auto-detect manager skill changes** — re-log the new jump radius when the
  Management skill of a DC's manager increases, so the player notices star-up events
  that affect ship range.

- [ ] **Finer DC ↔ DC minimum-delta steps** — make the `dn_dc_delta_min` slider
  adjustable in 1 % steps instead of 5 % steps.

---

## Completed

- [x] **Mod-managed buy/sell prices on DCs** — scan NPC stations reachable from any DC
  and set per-ware DC prices to the best market prices ± a configurable margin
  (default 5 %, off by default), with a selectable pricing strategy (attract trade /
  player margin / mixed). NPC trade routing then favours the player network.
  See [Configuration → Managed Prices](configuration.md).

- [x] **Per-DC local-price override** — opt a single DC out of the network-wide
  managed price so it only uses NPC stations in its own jump range (interact-menu
  toggle, save-persistent, no fallback to the network price).
  See [Configuration → Managed Prices → Per-DC override](configuration.md).

- [x] **Trade-score priority for the best-sell-price DC** — the DC nearest the most
  expensive reachable NPC buyer gets a small, configurable score boost in the
  Collector phase; below the factory-demand boost, so it acts as a tie-breaker only.

- [x] **Sell threshold vs. Min-Fill** — an explicitly configured sell threshold takes
  precedence over the global Min-Fill; "sell to all" wares keep a global minimum
  floor; one-shot sells are exempt.
  See [Configuration → Network Trade](configuration.md).

- [x] **Global options redesign** — options menu rebuilt along native X4 design
  principles (consistent buttons, navigation and back behaviour).

- [x] **Save compatibility** — the mod can be removed from a savegame; saves made with
  the mod load fine without it.

- [x] **Economy + drones + build parts ware-selection mode** — auto-configure mode 3
  adds `drone` and `buildsupply` tagged wares.

- [x] **Sell-role price bias** — NPC buyers paying above the average market price
  receive up to a 2× score boost:
  `score = min(src, dst) * clamp(buyer_price / avg_price, 0.5, 2.0) / (dist + 1)`.

- [x] **Full localisation** — all player-visible strings use t-file lookups
  (`{55701, N}`); English (l044) and German (l049) resources are complete.

- [x] **Network Trade tab** — per-ware sell/buy thresholds (network fill %) and
  one-shot quantities, configurable and persisted; the execution loop routes trades
  to the best-priced NPC station.

- [x] **Status sub-menu** — in-game summary of network health: idle/total Collectors
  and Traders per DC, fill bars, and a network-total summary row.
