# TODO

Open verifications and known issues. Planned features live in the
[Roadmap](docs/roadmap.md).

---

## Open Verifications (need in-game testing)

### Review fixes 2026-12-22 (branch `fix/review-2026-12-22`)

- [x] **Loading:** save with ships on the way, load: trades continue.
  *(in-game 2026-12-23: two one-shot trades in flight survived save/load and completed)*
- [ ] **Prices** (debug level 3): `[prices]` shows sell ≈ reference × (1 − margin) inside
  the range, no `Loss of data` lines, the station UI shows the same price in Cr.
- [ ] **Prio-DC:** load log says `Prio-DCs: 1`; it is filled above Min fill; the dropdown
  switches Prio on and off.
- [ ] **Normal DCs** rise above Min fill from factories/mines; after a while surplus
  traders sell (`SELL` in the log). Prio and critical targets are still served first.
- [ ] **Priority boost** on a build storage and a factory: `PRIO-BOOST` at level 3, still
  active after save/load, can be cleared.
- [x] **Threshold back to 0:** NPCs locked out on all DCs after about a minute, own
  freighters still load. Repeat with a buy threshold (closed per-ware buy rule is new).
  *(in-game 2026-12-23: sell and buy rules released on all open DCs in the next cycle)*
- [x] **Local storage lock** in the Network Trade tab: set, save, load, still set.
  *(in-game 2026-12-23: still active after save/load, sync skips the ware)*
- [x] **Roles:** unassign a ship via vanilla, role is gone after 2-3 min (`aufgeräumt`), no
  correctly assigned ship loses its role. Remove a role: ship behaves normally again.
  *(in-game 2026-12-24: role removed in the menu, ship back on the vanilla trade order; after the loss of a DC its 19 roles were cleared after 1-2 min)*
- [x] **New Ref-DC** with a different setup keeps its storage allocation.
  *(in-game 2026-12-24: changed with auto configuration off, the new Ref-DC kept its own amounts, the others followed)*
- [x] **Remove a DC** with managed prices: prices back to automatic.
  *(in-game 2026-12-23: 22 fixed prices and the rules released)*
- [x] **One-shot order**, also with several trader types on a DC.
  *(in-game 2026-12-24: one-shot purchase of 200 units scheduled at the cheapest seller)*
- [x] **New game:** mark a DC, sync runs, no hang.
  *(in-game 2026-12-23: Ref-DC set, sync incl. queued second run finished)*

- [x] **Menu paging:** station and ship pages show 30 entries with a dropdown in every row,
  previous/next work, changing a role stays on the page. Network trade page still pages.
  *(in-game 2026-12-24: 40 stations, 228 ships, 60 wares; page kept after a role change)*
- [x] **Characters:** no boxes or `[?]` in tab headers, menu and dropdowns ("Diff.", `[-]`);
  the active time window is readable.
  *(in-game 2026-12-24: map tab and options menu)*
- [x] **Settings hints:** the former blank rows show their text, long ones wrap completely
  (price strategy, managed prices, NPC access buffer); no visible backslashes; labels and
  dropdown options with parentheses are not cut off.
  *(in-game 2026-12-24: all hints readable)*

### Older items

- [x] **Temporary priority boost** — right-click a build storage or factory →
  *Distribution Network → DN: Boost priority temporarily*. Verify: the action appears
  on a **dock-less build storage** (previously had no DN menu); the chosen target
  receives more deliveries (look for `[DN][INF][collect] PRIO-BOOST +N` at debug level
  3); the boost auto-expires after `$dn_prio_boost_minutes` (default 30); the expiry
  timestamp survives save/load; *Clear priority boost* removes it immediately; and a DC
  correctly shows **no** boost action. Confirm the time math `player.age + N * 60s`
  resolves to the expected wall-clock duration.
  *(in-game 2026-12-24: action offered on a build storage, `PRIO-BOOST +20`, cleared at once)*

- [x] **Default trade rule auto-creation** — *"Do not trade with others"* is created
  lazily on the first DC assignment (`ui/dn_sync.lua`,
  `ensureClosedTradeRule` / `getEnsuredClosedRuleId`).
  - Test: start a new game, mark a station as DC, then check the log for
    `[DN][lua][tr] Default-Handelsregel 'Tausch nicht mit anderen' angelegt, ID=N`.
  - Expectation: the rule appears in the player trade-rule list (like vanilla
    `id=1 owner="player" factions="player" allow="1"`).
  - The code is fully `pcall`-wrapped and falls back to rule `1` on error, so it
    cannot block anything.
  *(in-game 2026-12-23: rule created, ID=1)*

- [x] **Per-DC local-price override** — verify end-to-end: the interact toggle sets and
  clears the flag, the flag survives save/load, a flagged DC's prices differ from the
  network price when its own range is smaller, and a ware with no local NPC correctly
  gets **no** override (no fallback). Check the `[prices] LOKALE Festpreise …` log and
  the Lua `Festpreise: … LOKAL` line.
  *(in-game 2026-12-24: flag set, prices written with `LOKAL`, still active after save and load)*

- [ ] **DC ↔ DC minimum delta** — needs end-to-end verification with asymmetric DC
  sizes (small DC vs. very large Prio-DC). *(Log-verified working: 24.7k correct
  "Quelle nicht ausreichend voller" skips; delta is fill-fraction based, so
  size-asymmetry-safe. Does NOT prevent under-filled ships — that is the separate
  new `$dn_collect_min_fill` trip-fill gate.)*

- [ ] **Verify min-trip-fill gate** (`$dn_collect_min_fill` / `$dn_collect_max_defer`
  / `$dn_collect_min_fill_score`) end-to-end: confirm trickle wares (e.g. silicon
  carbide at ~48/cycle) now defer and ship fuller, and that the score / demand /
  near-full-source / max-wait exemptions still deliver urgent and surplus wares
  without starvation. Specifically check that **far** build-storage/factory targets
  (score < 100) now defer their small amounts and get picked up as secondary wares on
  a fuller trip, while **same-sector** high-prio targets (score ≥ 100) still ship
  immediately. Watch for `DEFER (zu leer)` and the higher fill ratios in `ZUGEWIESEN`.

- [ ] **NPC sell-limit overrides** — confirm that `find_buy_offer` / `find_sell_offer`
  with `tradepartner=$ship` honours per-ware sell-limit overrides on NPC stations
  (i.e. an NPC will not sell below its configured reserve).

- [ ] **Network best-price selling** — verify surplus sells at the network-best price
  (`$dn_sell_best` cache, look for `[DN][INF][sellcache]` + the chosen buyer price in
  `[DN][INF][sell] SELL`), that `$dn_sell_pull` (`[DN][INF][sellpull]`) routes wares to
  the best-paying DC without thrashing, transported amount ≤ buyer appetite, and that
  consumption demand still outranks sell-pull (urg ≤ 0.49). Tune
  `$dn_sell_relay_discount` if relays reach too far / too short. Note: sell-pull only
  works if the target DC already has the ware allocated (NetTrade wares via auto-config).

- [ ] **Network best-price buying** — verify surplus traders buy at the network-cheapest
  price (`$dn_buy_best` cache, look for `[DN][INF][buycache]`), that a DC with only an
  expensive local seller is suppressed (`[DN][INF][buy] SUPPRESS …`) when another
  connected DC can source cheaper after the per-hop markup, and that the goods then
  reach the suppressed DC via the collect loop. Confirm the 350-vs-554 field-coils
  spread no longer occurs and that the cheapest/only source DC still buys. Tune
  `$dn_sell_relay_discount` if suppression reaches too far / too short.

- [ ] **Multi-ware-trip stress test** with > 3 wares — is the cargo-room estimate
  `cargo.capacity.{transport}` accurate when secondary wares share the same physical
  bay but have different volumes?

---

## Future Suggestions (not scheduled)

- [ ] **Multi-stop collect trips (consolidation / distribution runs)** — the secondary
  "Beiladung" loop (`dn_core.xml:4448-4478`) only adds wares that the **same** source
  sells *and* the **same** destination buys (strict 1-src → 1-dst, Phase-1 buys /
  Phase-2 sells queue). This rarely triggers for single-product factories, so it mainly
  helps multi-ware hubs/warehouses. The high-value distribution-network case the current
  model cannot do:
  - **Same destination, multiple sources** (consolidation run): a build storage needing
    N wares from N different suppliers — one ship visits several sources, then unloads
    once. This is what would actually help build-storage supply.
  - **Same source, multiple destinations** (distribution run from a hub).

  Both need a **multi-stop queue** (>1 buy- or sell-station per trip) — a bigger change
  than the current scheme.
- [ ] **Demand-driven Beiladware selection** (cheaper incremental win, stays
  point-to-point) — when the source is a build storage/warehouse, let Beiladung also
  consider wares the **destination demands** (via the demand table) instead of only
  iterating the source's `tradewares.list`; i.e. intersect "what dst needs" with "what
  src has".

---

## Known Bugs / Small Fixes

- [x] **Lost DC:** ships without a commander were filed under null (script errors) and the
  fallback to the last known DC never worked. Fixed and checked in-game 2026-12-24.

- [x] **Unreachable sectors:** `gatedistance` is -1 without a path, the code only handled
  null. Fixed with `DN_Normalize_Distance`; no such sector in any log or save so far, so
  not seen in-game.

- [x] **`$dn_park` marker set fails (all out-of-sector ships, not just some)** —
  `set_value $ship.$dn_park` failed 100% for just-loaded / out-of-sector ships
  (`Failed to set component.{…}.$dn_park`), ~90 error-log lines per session. The
  marker was **write-only and functionally dead** (every read was a cleanup
  `remove_value`; no decision-gate, no lua/aiscript reader), so it was removed
  entirely rather than moved to the pilot. Park orders (move/dock) are unaffected.

- [ ] **English localisation incomplete** — some English UI strings are missing or
  awkward; review and complete the l044 texts.

- [ ] **"Player margin" label unclear** — rework the label of the player-margin
  setting in the options UI.
