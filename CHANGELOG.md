# Changelog

All notable changes to **Distribution Network** are documented here.
The `version` attribute in `content.xml` counts up by one per release (e.g. `133` = 1.2.13).

---

## [1.2.13] — 2026-12-30

Includes the fixes of the 2026-12-22 review. Tested in-game on 2026-12-23, -24 and -28; results
in `TODO.md`.

### Changed (noticeable)
- **Prio-DCs are really filled up to Max fill** and **managed prices leave the ware
  minimum**. Both features had no effect before.
- **Factories and mines fill normal DCs up to Max fill** (was Min fill), so sell thresholds
  above Min fill can be reached. Transfers between DCs still stop at Min fill.
- The **build-storage priority** setting is used now (was always 100). With a value below
  a critical factory (base + 2·δ), factories go first.
- **sn_mod_support_apis** is a required dependency (it was in practice).
- **Translated:** the settings tooltips, the Network Trade tab and the network overview
  tab were German in every language.
- **Clearer texts** in English and German. The pricing strategy "Player margin" is now
  "Highest profit per unit". "Prio-DC Min/Max Fill" is now "DC min/max fill", as it applies to
  all DCs. Several tooltips described something the setting does not do.

### Fixed
- **Idle ships:** transports without an offer at source or target no longer block the selection
  (they made up more than half of it, ships waited although other trades were possible).
- **Best buyer / prices:** hostile and unknown stations no longer count.
- **Extra wares between DCs** follow the minimum difference in fill, like the main ware.
- **Prices:** the total price of an offer was compared instead of the unit price, and the
  margin was lost in a money conversion. Affects managed and local prices, best buyer,
  cheapest seller, relay discount and buy suppression.
- **Loading** no longer cancels the running trades of all DN ships.
- **Prio-DC / Local prices** flags take effect; the station dropdown switches them
  correctly; removing a DC clears them.
- **Temporary priority boost** works (was rejected by the engine, but reported as set).
- **Sell/buy threshold back to 0** locks NPCs out again on all DCs.
- **Local storage locks** and the record of managed prices survive loading (they were tied
  to an id that changes on every load). **Existing locks have to be set once more.**
- **New Ref-DC** keeps its own configuration; for the first setup the action is offered on
  any own station.
- **Removing a DC** removes the fixed prices and per-ware rules set by the mod.
- **Roles:** orphaned roles are cleaned up; removing a role removes the DN default order.
- **One-shot orders** are restored if the trade fails, and use a trader that fits the ware.
- **Sector ware ban** covers surplus traders, extra cargo and left-over storage limits.
- **Extra cargo** of sell/buy trips respects the configured thresholds.
- **Auto-Configure** mode "build parts" adds the build parts.
- **Network Trade tab:** no stale values, no repeated one-shot orders, correct column limit.
- **New game:** the mod starts without saving and loading first.
- **Station and ship lists in the menu** are split into pages of 30. The engine shows at
  most 40 dropdowns, so further rows had no role dropdown.
- **Unreadable characters** in tab headers and menu texts (dashes, arrows, delta, role
  "none") and the unreadable active time window in the network overview.
- **Hints in the settings menu are visible** (they were blank rows), as are all texts in
  parentheses, e.g. units and option details. X4 drops unescaped parentheses in texts.
- **Unreachable sectors** (no gate connection) are no longer treated as in range.
- Sold DCs are dropped; debug level 0 silences the sync log; fewer engine errors from
  wrecks and unfinished stations.
- **Debug-log spam removed (~821 lines/session).** Two vestigial markers were
  written as MD `$variables` on the *ship* component, which the engine cannot set
  for a just-loaded or out-of-sector ship — logging `Failed to set component…`
  every time (`$dn_role` ~731×/load, `$dn_park` ~90×/session). Neither write ever
  did anything: ship roles persist via the `player.entity` flat lists (unchanged),
  and the `$dn_park` marker was write-only dead code. Both are gone; the debug log
  now surfaces real errors instead of drowning them.
- **Post-reload role detection in the menus.** Retag, the ship-tag toggle, and the
  one-click-DC group-reuse read the role from `$ship.$dn_role`, which was always
  `null` after a reload — so they silently no-op'd. They now read the live role
  table `global.$dn_ship_roles` (as the collect/sell/monitor loops already do).

### Docs
- Corrected the persistence documentation (`dn_core.xml` header, `ship-roles.md`,
  `internals.md`): ship roles live in `global.$dn_ship_roles` (in-session) +
  `player.entity.$dn_saved_role_ships/_kinds` (persistent), **not** on a ship/pilot
  `$var`. The legacy `pilot.$dn_role` tag is read once for one-time migration only.

---

## [1.2.12] — 2026-07-15

### Added
- **Sector ware ban** (opt-in, *Settings → Extension Options*). DCs now ignore
  wares that are illegal in the DC's own sector — no buy offer, no storage
  allocation, and own traders/collectors skip them — so illegal goods no longer
  pile up in a sector where they can't be sold. Surplus already in a banned DC
  still drains out via other (legal) DCs; the sell offer is never zeroed.
  Detection uses `illegalto.{zone.policefaction}.{faction.player}`.

### Performance
- **Ware-Sync rewritten as a multi-frame phase machine** — eliminates the
  micro-stutter the monolithic sync caused on large networks. The work is now
  time-sliced across frames: one galaxy scan per cycle, a per-DC reach cache
  (refreshed every 3rd cycle / on change), sliced price + DC + demand phases,
  and double-buffered caches that are swapped atomically so consumers never read
  a half-built table. See [Internals](docs/internals.md#ware-sync-phase-machine).

### Fixed
- **Managed prices (festpreise) now actually apply.** The feature had never
  worked; two stacked bugs hid each other:
  1. The price table reached Lua **empty** — a string used as an MD table key
     must be a `$`-prefixed identifier (`.{'$' + $id}`); a bare string key is
     rejected on X4 9.x (`Failed to set table[]`).
  2. Fixing (1) revealed the price override never applied — `SetContainerWarePriceOverride`
     is **"restricted" via `ffi.C.*`** (Protected UI mode). It is now called as
     the exe-injected **bare global** (as the vanilla station menu does). Only
     the DC station's local price is set, never the global market.
- **Festpreise are cleared when disabled.** Overrides DN set are tracked and
  reconciled each cycle, so switching the feature off (or a ware leaving the
  network) removes exactly DN's own overrides — the player's manual prices are
  left untouched. Persisted across save/load.
- A Lua truthy-zero bug: MD booleans arrive as `0`/`1` numbers and `0` is truthy
  in Lua — the set-buy/set-sell flags are now checked as `== 1`.

### Known limitations
- The multi-frame sync introduces a few **transient** cache-timing effects
  (torn price/routing caches during the sync window, ≤3-cycle reach staleness
  after a manager skill level-up, a one-cycle split if festpreise are toggled
  mid-sync). All self-correct on the next cycle — see
  [Internals → Known trade-offs](docs/internals.md#known-trade-offs-multi-frame-timing).

---

## [1.2.11] — 2026-07-06

### Fixed
- **Pilotless ships were still assigned** (v130 didn't skip them). `$ship.assignedpilot?`
  used the `?` existence operator, which only checks the lookup path is valid and returns
  true even when the value is null. Corrected to `$ship.assignedpilot.exists` — the
  null-safe vanilla idiom (`$ship.pilot.exists`). Pilotless ships are now genuinely
  skipped, eliminating the `Failed to set …$dn_role` error for them.

---

## [1.2.10] — 2026-07-06

### Fixed
- **Pilotless ships were assigned instead of skipped** (v129 one-click assign). The pilot
  guard used `pilot` (currently in the seat); it now uses `assignedpilot` (has a captain),
  matching vanilla's own `orderAssignCommander` gate. Ships without a captain are skipped.
- **Ships hung unassigned** — the first surplus trader (and others) ended up in the general
  ship list with no commander and no group. Root cause: assigning via `subordinategroupid`
  as the *only* subordination call is unreliable (no vanilla MD precedent). Ships are now
  subordinated reliably first (`assignment=trade`, the "Trade for Commander" equivalent),
  then best-effort moved into the dedicated group. If the group move fails, the ship stays
  correctly in the trade group instead of hanging. Removed the fragile
  `set_subordinate_group_assignment` relabel step.

---

## [1.2.9] — 2026-07-05

### Added
- **One-click role assignment on a DC.** Select freighters, right-click a distribution
  center, and use *Distribution Network → DN: Assign as Collector/Distributor* (or
  *DN: Assign as Surplus Trader*) to set the commander, the subordinate group and the
  DN role in a single step — replacing the previous four-step workflow (native "Trade
  for Commander" followed by a separate DN-role right-click on the ship). The entries
  only appear when the right-clicked target is a DC and ships are selected.
- **Automatic subordinate-group separation (Alpha…Epsilon).** Collectors/distributors
  and surplus traders are sorted into separate station subordinate groups for clarity.
  Group selection: (1) reuse an existing group that already holds ships of the same
  role, (2) otherwise take the highest free group (Epsilon first), (3) if all five
  groups are occupied, fall back to the trade group as before. Existing ships are not
  re-sorted (applies to newly assigned ships only). Implemented natively via
  `set_object_commander` (a relationship, not a queued order), so there is no order
  race and `dn_collect` stays the active default order.

---

## [1.2.8] — 2026-07-05

### Fixed
- **Ship role leaked across vanilla unassign.** A ship removed from its DC via the
  vanilla "unassign" button kept its DN role (collector/distributor) and its
  `dn_collect` default order, so re-assigning it to a DC immediately put it back in
  the role instead of giving it the standard command. The monitor loop now clears
  orphaned roles: ships no longer subordinate to any registered DC (resolved live
  via the commander chain) lose the role after 2 cycles (~120s; the sticky cache is
  deliberately not treated as valid, since it survives a vanilla unassign).
- **Stale open sell rule.** A ware no longer managed by the NetTrade rule loop
  (`sell_pct=0`) could retain a per-ware "no restriction" sell rule from an earlier
  `sell_pct>0` phase, so NPCs kept buying it from a DC (reproduced:
  `advancedelectronics` on one DC). The sync now resets such orphaned per-ware sell
  rules back to the closed station rule.

---

## [1.2.7] — 2026-07-04

### Changed
- **Template feature extracted** into the standalone mod `station_templates`.
  Marking template sources, assigning member stations and the proportional
  template sync are no longer part of Distribution Network. All remaining
  functionality (DC sync, collector/distributor loops, NetTrade, options menu)
  is unchanged.

### Migration
- The legacy save keys `$dn_saved_template_refs` / `$dn_saved_template_pairs`
  are no longer written but are left intact in existing saves so that
  `station_templates` can migrate them once on first run.

---

## [1.2.1] — 2026-06-27

### Fixed
- **Priority boost now actually works on pure (dock-less) build storages.** The
  1.2.0 entry claimed the menu entry appears on dock-less build storages, but the
  interact menu hands over a `class.object` marker, not the `class.buildstorage`
  container the Collector loop delivers to (verified `eqobj=0`, `samezone=1`). The
  old entry was both missing *and* would have anchored the boost on the wrong
  component. The marker is now resolved to the real build storage in the same zone
  (zone-scoped `find_object`, no galaxy-wide scan), so the boost lands on the
  component the loop reads.
- **Role total count.** Use `keys.count` instead of `keys.list.count` for the
  authoritative live ship-role total (the double indirection was redundant).

### Changed
- Removed temporary delta-column diagnostic logging in the network-overview tab
  (it logged unconditionally per station per refresh).

---

## [1.2.0] — 2026-06-23

### Added
- **Temporary priority boost (right-click).** A build storage or factory can be
  given a temporary priority boost via *Distribution Network → DN: Boost priority
  temporarily* in its interact menu. While active it adds `$dn_prio_boost_amount`
  (default +20) to the destination priority in the Collector loop, so the network
  routes more wares there. The boost auto-expires after a configurable duration
  (`$dn_prio_boost_minutes`, default 30 min) — stored as an expiry timestamp on the
  station, so it survives save/load and needs no cleanup. The menu entry now also
  appears on **dock-less build storages**, which previously had no DN actions at all.
- **Finer DC↔DC minimum-delta steps.** The `dn_dc_delta_min` slider is now
  adjustable in 1 % steps instead of 5 %.

### Fixed
- **Ship roles now survive captain changes.** A ship's DN role (transport/sell) was
  persisted only as a tag on its *captain* (`pilot.$dn_role`). Re-crewing or swapping
  the captain dropped the tag, so on the next reload the ship silently fell out of the
  network — it kept the *DN: Park mode* default order (looked managed) but was never
  gathered into any DC's collector pool again. This stranded large haulers (e.g. a
  63 000 m³ gas freighter sitting idle while liquids piled up unmoved at the mines).
  The role is now anchored on the **ship** (`$ship.$dn_role`) for within-session
  captain-change robustness; the durable cross-save store is the player-entity list
  pair (`$dn_saved_role_ships` / `$dn_saved_role_kinds`, see next entry). Ships that
  already lost their role need a one-time re-assignment.
- **All ship roles no longer vanish on reload.** Two compounding bugs: (1) Init
  reconstructed roles only from the ship/captain tag (`$ship.$dn_role` /
  `pilot.$dn_role`), and the captain-anchor change additionally *deleted* the old
  working `pilot.$dn_role` tag during migration — yet `$ship.$dn_role` does **not**
  persist reliably across save/load (reproduced: 10 roles before saving → 0 after
  loading). (2) The durable player-entity list pair (`$dn_saved_role_ships` /
  `$dn_saved_role_kinds`) was *never written on role assignment* — `DN_Set_Ship_Role`
  / `DN_Remove_Ship_Role` and their callers never signalled `DN_Save_State`, so those
  lists stayed empty and were saved empty (verified in the savegame: `dn_saved_dcs`
  held 6 components, `dn_saved_role_ships` was an empty list). Net effect: assigning
  roles worked live (status showed the correct counts) but every collector/trader
  silently lost its role on the next load. Fix: role assignment/removal now signals
  `DN_Save_State` (in the core cues, so every path — options menu and interact mass
  assign — is covered), and Init reconstructs primarily from those player-entity
  lists (persist reliably, same mechanism as the DC list). The ship/captain tags
  remain as a fallback/migration path for old saves.
- **Collector count no longer flickers low right after a mass (re)assignment.** All
  per-DC ship counts (Collector loop, options-menu *Network status*, overview tab)
  derived a ship's home DC live from the `commander` chain every scan. Assigning a
  role does `cancel_all_orders`, which transiently breaks that chain for grouped
  subordinates — so freshly assigned ships dropped out of their DC for a few cycles
  (e.g. status showed *9* of *13* collectors, climbing back over ~20 s) and were not
  dispatched during that window. A sticky per-ship DC cache (`$dn_ship_dc`, updated
  whenever the chain resolves) is now used as a fallback while the commander link is
  momentarily unresolvable, keeping the count and the dispatch stable.
- **Produced-and-consumed surplus is now collected.** The intermediate-product
  filter only blocked *pure inputs* now (ware is a resource AND not produced);
  previously any ware a station both produced and consumed was dropped as a
  collect source — so a station with a large net surplus and an active sell offer
  (e.g. refined metals) was never distributed and downstream factories starved.
  `find_sell_offer` in Phase E remains the final gate on actual surplus.

### Added
- **Minimum trip fill (anti-empty-freighter).** A collect trip is only dispatched
  when it fills the relevant cargo bay to at least `$dn_collect_min_fill` (default
  50 %, incl. secondary wares); otherwise it is deferred so the ware accumulates and
  the next trip runs fuller. Exemptions: high trade score, high target demand,
  near-full source (surplus must drain), and a max wait
  (`$dn_collect_max_defer`, default 600 s) to prevent trickle wares from starving.
- **Configurable "haul small amounts anyway" score threshold**
  (`$dn_collect_min_fill_score`, default 100). Above this trade score a too-small
  trip ships immediately instead of being deferred. Replaces the old hard-coded
  build-storage exemption and now applies uniformly to build storage **and**
  factories. Because score = priority / (jumps + 1), a high threshold demands both
  high priority **and** short distance — so small amounts are only fetched directly
  when the detour is negligible; farther targets accumulate and ride along as
  secondary wares on a fuller multi-ware trip.
- **Network-wide best-price selling.** Surplus is now sold at the best
  price-after-distance across the DC network. The sync loop caches each DC's best
  reachable NPC buyer (price + amount); a per-inter-DC-hop price discount
  (`$dn_sell_relay_discount`, default 10 %/hop) decides when moving a ware to a
  better-paying DC is worth the transport, and the existing collect loop performs
  the move (amount-capped by the buyer's appetite, ranked below consumption demand).
  The sell loop then reads the cached best buyer and re-validates the live offer at
  execution. Fixes surplus selling far below reachable prices (e.g. medicine at
  58 Cr while 88–89 Cr buyers were in range) and removes the per-cycle NPC rescan.
- **Network-wide best-price buying.** Surplus traders now buy at the network's
  cheapest price-after-relay. The sync loop caches each DC's cheapest reachable
  NPC seller (`$dn_buy_best`, built in the same scan pass as the sell cache). A
  DC suppresses a local buy when another connected DC can source the ware cheaper
  — its cached price marked up per inter-DC hop (reusing `$dn_sell_relay_discount`,
  default 10 %/hop) — and the existing collect loop relays it over. The buy score
  also gains a price bias so the cheaper local seller wins among the rest. Fixes
  buying far above reachable prices (e.g. field coils at 554 Cr while 350 Cr
  sellers were reachable from another DC).

---

## [1.1.0] — 2026-06-12

### Added
- **Mod-managed buy/sell prices on DCs** — scan reachable NPC stations and set per-ware
  DC prices to the best market prices ± a configurable margin (default 5 %, off by default).
- **Pricing strategy** setting — *attract trade* (default), *player margin*, or *mixed*.
- **Per-DC local-price override** — opt a single DC out of the network price so it only
  uses NPC stations in its own jump range (interact menu toggle, save-persistent).
- **DN network overview tab** in *My Property* — collapsible stations and transporters,
  own icon, profit/loss view, Network-Trade link and trader list.
- **Network Trade station tab** improvements — per-ware storage-limit lock, scroll fix,
  DC-type and auto-configure hints, ware-sync button.
- **Status page** — graphical fill bars instead of percent text.
- **Dynamic trade-rule loop** to control NPC access for network trade; default trade rule
  *"do not trade with others"* is created automatically on first DC assignment.

### Fixed
- Collector/Distributor loop repaired + division-by-zero (v110).
- Network-status idle counter.
- Network-Trade wares are always buyable/sellable after sync.
- New-game hang on first start; trade-rule responsiveness.

### Performance
- Ship-independent sell-offer pre-check before collector planning.
- Top-K selection per cargo type before the phase-D sort.
- Multi-frame distribution — one DC processed per frame.
- O(1) DC-membership set instead of repeated list scans.
- Static sector-distance cache for phase C.

---

## [1.0.9] — 2026-05-30

### Added
- **Save compatibility** — the mod can be removed from a savegame again.
- First version of **managed fixed prices** on DCs (best NPC prices ± margin).
- **Price tie-breaker** — the DC with the best sell price gets a small collector score boost.
- Options menu: action entries and navigation rows as real buttons, Network-Trade
  pagination and filter, DC↔DC delta label.

### Fixed
- Compatibility shim for the SMAPI options-menu crash under X4 9.x.
- `@`/`?` parser error that made the global settings menu unopenable.
- Selectable-row navigation and *Back* buttons on all pages.
- Guards against stale ship references; multi-select ships sorted into the
  Custom Actions group; Network-Trade filter-checkbox sizing.

---

## [1.0.8] — 2026-05-27

### Changed
- **Global options menu redesigned** along native X4 design principles; *Back* buttons
  and a stable main menu when opening.
- Sell threshold: an explicitly configured `sell_pct` takes precedence over the global
  Min-Fill; "sell to all" wares keep a global minimum floor.

---

## [1.0.7] — 2026-05-26

### Added
- **Demand-driven allocation** — wares not used by any consumer are only stocked to
  current inventory + 2 %.
- X4 modding notes (MD bridge, FFI, UI/design, sync) added to the repository docs.

---

## [1.0.6] — 2026-05-26

### Added
- Stock floor (minimum inventory) setting.
- Auto-configure toggle on the Reference DC.

---

## [1.0.5] — 2026-05-26

### Added
- Cargo-allocation synchronisation across DCs.

### Fixed
- Auto-configure fix.

---

## [1.0.4] — 2026-05-26

### Added
- Aggregate checkbox — occupancy shown across all DCs.

---

## [1.0.3] — 2026-05-26

### Added
- Network-Trade tab in the station info panel.

---

## [1.0.2] and earlier

Initial development (DC marking, ware sync, Collector/Distributor and Surplus-Trader
ship roles, priority system, templates, auto-configure, localisation) — predates
version control.
