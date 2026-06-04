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

- [ ] **`$dn_park` marker set fails for some ships** — `set_value $ship.$dn_park`
  (park-marker) logs `Failed to set component.{…}.$dn_park to value 1` for certain
  ships in `DN_Do_Collect` (~line 3637) and `DN_Do_Sell` (~line 2659). Non-fatal
  (execution continues, the move/dock order and trade order still get created) and
  ship-specific — the ships exist and other properties read fine, only the direct
  component `$`-var set is rejected. Likely fix: store the marker on the pilot
  (`$ship.pilot.$dn_park`, more robust per modding notes) instead of directly on the
  ship, updating all read sites consistently. Needs in-game testing since the park
  system is load-bearing.

- [x] **Sell threshold on DCs** — the global Min-Fill is a *default* sell floor,
  but an explicitly configured threshold always takes precedence.
  - **NetTrade-driven sell** (`md/dn_core.xml`, `DN_Do_Sell` legacy loop + Phase 0
    `sell_cont`): the local sell floor a DC must stay above is
    `min(Min-Fill, sell_pct)`, so a configured `sell_pct` below Min-Fill is
    honoured (the network sells down to it). One-shot sells (`sell_once`) are fully
    exempt from any threshold until the configured quantity is sold.
  - **Sell-to-all rule sync** (`ui/dn_sync.lua`, `syncDC` sell `ownRule` branch):
    when the player set no explicit per-ware sell limit, the DC's sell limit is
    floored at `prioMinPct * refLimit` (Min-Fill) so a sell-to-all ware is not
    drained to 0. An explicit per-ware sell limit on the Reference DC counts as-is
    and is never raised to Min-Fill.
  - The mod-managed internal-distribution path (sell limit 0, protected by "no
    trade with others") is intentionally left untouched.
  - Documented in `docs/configuration.md` → *Network Trade → Sell threshold vs.
    Min-Fill*.

---

## Planned Features

- [ ] **Per-ship cargo statistics** — in the interact menu: lifetime tonnage moved,
  last 10 trades, average jump distance. Useful for spotting underused freighters.
  Maybe also with an Tab in Information Menu.

- [ ] **Build-storage donor list** — allow a Prio-DC to temporarily serve a named
  build storage at higher priority while a specific module is queued.

- [x] **Mod-managed buy/sell prices on DCs** — scan all NPC stations reachable from
  any DC, find the cheapest seller and most expensive buyer per ware, and set each
  DC's per-ware buy/sell price to those values ± a configurable margin (default ≈ 5 %).
  This makes DCs automatically the best trade partners in the player network and
  causes vanilla NPC trade-routing to favour them. Periodic re-scan in the sync loop
  with caching.
  - **Scan** (`md/dn_core.xml`, `DN_Do_Sync`): once per Ware-Sync cycle, builds the
    set of NPC stations reachable from any DC (per-DC manager jump range), then for
    each **Network-Trade-configured** ware (perf: only `sell_pct`/`buy_pct`/one-shot
    > 0) finds the cheapest NPC seller and the most expensive NPC buyer via
    `find_sell_offer`/`find_buy_offer` (`.price`). Targets: DC sell =
    `cheapest_seller × (1 − margin)`, DC buy = `most_expensive_buyer × (1 + margin)`,
    clamped to the ware's min/max price. Stored in `global.$dn_managed_prices`
    (ware-id-string keyed → bridge-safe) and mirrored to
    `player.entity.$DN_ManagedPrices` + flag `$dn_manage_prices`.
  - **Apply** (`ui/dn_sync.lua`, `applyManagedPrices`): per DC (driven by the existing
    per-DC sync event) calls `SetContainerWarePriceOverride(dc, ware, isbuy, price)`.
  - **Settings**: toggle `$dn_manage_prices` (default **off**) + `$dn_price_margin`
    (default 5 %), in the DN options menu, persisted. Re-scan cadence = sync loop.
  - **Pricing strategy** `$dn_price_strategy` (0 = attract trade [default], 1 = player
    margin, 2 = mixed) selects which reference each side uses: attract = undercut
    cheapest seller / outbid priciest buyer (flow); margin = sell near priciest buyer /
    buy near cheapest seller (profit/unit); mixed = attract sells + cheap buys. Both
    NPC scans now run for sell- and buy-wares so each strategy has its reference (with
    fallback). Dropdown in the Festpreise section, persisted; texts 1080–1084.
  - **Caveat**: for NPC routing to actually favour a DC the ware must be tradeable
    with others on that DC (i.e. not blocked by *"do not trade with others"*); the
    managed prices also bias the mod's own Surplus-Trader DC selection (price score).

- [x] **Trade-score priority for best-sell-price DC** — once mod-managed prices is in
  place, give the DC with the highest sell-price for a given ware a small score boost
  in the Collector phase. Priority must stay below factory-demand boost — closer to
  a tie-breaker than a hard preference.
  - Implemented: the Ware-Sync managed-prices scan now records, per sell-ware, the DC
    nearest the most expensive reachable NPC buyer (`global.$dn_best_sell_dc.{ware}`,
    reusing the existing NPC scan so no extra `find_*_offer` cost). In `DN_Do_Collect`
    the destination-DC scoring adds a small flat boost (`global.$dn_price_boost_magnitude`,
    default 8) to that DC, gated on `$dn_manage_prices == 1`. Magnitude is < demand boost
    (max 50) and < `prio_stage_delta` (20) so it never crosses a priority stage — pure
    tie-breaker. Configurable via a new slider in the Festpreise settings section
    (texts 1078/1079); saved as `$dn_saved_price_boost_magnitude`. Validation logs:
    `[prices] Beste Verkaufs-DC fuer …` and `[collect] Preis-Boost: …`.

- [x] **Per-DC local-price override** — opt a single DC out of the network-wide managed
  price so it uses only its *own* reachable NPC stations. Toggle in the interact menu
  (right-click DC → *DN: Local prices (own range only)*), stored on
  `station.manager.$dn_local_prices` + persistent `player.entity.$dn_saved_local_dcs`
  (restored on load). When flagged, `DN_Do_Sync` computes a per-DC, ware-string-keyed
  price table from that DC's own jump-range NPC scan (same global strategy + margin) and
  attaches it to the per-DC sync job (`player.entity.$DN_SyncJobs.{seq}.$LocalPrices`).
  `applyManagedPrices` (`ui/dn_sync.lua`) uses the job's local table exclusively when
  present — **no fallback** to the network price, so a ware with no local NPC gets no
  override. Texts 122/123; documented in `docs/configuration.md` → *Managed Prices →
  Per-DC override*.
  - [ ] **Needs in-game testing** — verify end-to-end: interact toggle sets/clears the
    flag, the flag survives save/load, a flagged DC's prices differ from the network
    price when its own range is smaller, and a ware with no local NPC correctly gets no
    override (no fallback). Check `[prices] LOKALE Festpreise …` log and the Lua
    `Festpreise: … LOKAL` line.

- [ ] **Auto-detect manager skill changes** — re-log the new jump radius when the
  Management skill of a DC's manager increases, so the player notices star-up events
  that affect ship range.

- [x] **Redisign Globel Options** — Global Options are not consistent in design and 
  should be looked at.

- [x] **Save Compatiblity** — Make it possible to remove the Mod. At the Moment the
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
