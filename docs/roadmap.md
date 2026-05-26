# Roadmap

Open items, planned features, and ongoing investigations — in no particular priority order.

---

## Open Bugs

- [ ] **`SetContainerNPCTrade` sandbox restriction** — the automatic *"Do not trade
  with others"* policy applied on DC marking may silently fail on some setups.
  The interact-menu action inherits the same restriction. Needs either a
  UI-event-driven dispatch or an alternative API call.
  **Workaround:** set the policy manually in the station UI.

- [ ] **DC ↔ DC minimum delta** — needs end-to-end verification with asymmetric DC
  sizes (small DC vs. very large Prio-DC).

- [x] **Sell threshold on DCs** — ensure the minimum sell threshold on DCs always
  matches at least the globally configured threshold when *sell to all* is active.
  Implemented in `ui/dn_sync.lua` (`syncDC`, sell `ownRule` branch): when a ware is
  sellable under the user's own trade rule (sell-to-all), the per-ware sell limit
  override is clamped to at least `prioMinPct * refLimit` (the global Min-Fill
  threshold). Prevents a DC from selling a ware down to 0 to NPCs when no explicit
  override was set. The mod-managed internal-distribution path (sell limit 0,
  protected by "no trade with others") is intentionally left untouched.

---

## Planned Features

- [ ] **Per-ship cargo statistics** — in the interact menu: lifetime tonnage moved,
  last 10 trades, average jump distance. Useful for spotting underused freighters.
  Maybe also with an Tab in Information Menu.

- [ ] **Build-storage donor list** — allow a Prio-DC to temporarily serve a named
  build storage at higher priority while a specific module is queued.

- [ ] **Mod-managed buy/sell prices on DCs** — scan all NPC stations reachable from
  any DC, find the cheapest seller and most expensive buyer per ware, and set each
  DC's per-ware buy/sell price to those values ± a configurable margin (default ≈ 5 %).
  This makes DCs automatically the best trade partners in the player network and
  causes vanilla NPC trade-routing to favour them. Periodic re-scan in the sync loop
  with caching.

- [ ] **Trade-score priority for best-sell-price DC** — once mod-managed prices is in
  place, give the DC with the highest sell-price for a given ware a small score boost
  in the Collector phase. Priority must stay below factory-demand boost — closer to
  a tie-breaker than a hard preference.

- [ ] **Auto-detect manager skill changes** — re-log the new jump radius when the
  Management skill of a DC's manager increases, so the player notices star-up events
  that affect ship range.

- [ ] **Redisign Globel Options** — Global Options are not consistent in design and 
  should be looked at.

- [ ] **Save Compatiblity** — Make it possible to remove the Mod. At the Moment the
  Save refuses to load if it is saved once with this mod.

---

## Completed

- [x] **Economy + drones + build parts ware-selection mode** — implemented as mode 3.
  Calls `addWaresFromTag("drone")` + `addWaresFromTag("buildsupply")` in
  `onAutoConfigure`. Exposed in the settings dropdown, persisted as
  `$dn_saved_autoconfig_all_wares = 3`.

- [x] **Sell-role price bias** — NPC buyers paying above the average market price now
  receive up to a 2× score boost. Formula:
  `score = min(src, dst) * clamp(buyer_price / avg_price, 0.5, 2.0) / (dist + 1)`.

- [x] **Full localisation** — all player-visible strings in `dn_menu.xml` and
  `dn_interact.xml` use `{55701, N}` t-file lookups. Both English (l044) and German
  (l049) resources are complete.

- [x] **Network Trade tab** — per-ware sell/buy thresholds (network fill %) and
  one-shot quantities are configurable and persisted. The Phase-0 execution loop reads
  these thresholds and routes trades to the best-priced NPC station.

- [x] **Status sub-menu** — in-game summary of network health: idle/total Collectors
  and Traders per DC, average fill %, and a network-total summary row.

---

## Investigations

- [ ] Confirm that `find_buy_offer` / `find_sell_offer` with `tradepartner=$ship`
  correctly honours per-ware sell-limit overrides on NPC stations (i.e. an NPC will
  not sell below its configured reserve).

- [ ] Stress-test the multi-ware-trip pattern with > 3 wares: is the cargo-room
  estimate `cargo.capacity.{transport}` accurate when secondary wares share the same
  physical bay but have different volumes?
