# Internals

This page documents the technical architecture of Distribution Network. Intended
for developers and advanced users who want to understand how the mod works or
extend it.

> For X4 modding pitfalls learned during development see [MODDING_NOTES.md](MODDING_NOTES.md).

---

## File Structure

```
md/
  dn_core.xml       Persistent state, loops, action cues, ship-order logic
  dn_menu.xml       Global options menu (sn_simple_menu_api)
  dn_interact.xml   Right-click interact-menu group (sn_simple_menu_api)
  dn_log.xml        Debug logging helpers
aiscripts/
  order.dn.collect.xml   Parking / fallback order for idle Collector ships
ui/
  dn_sync.lua       FFI calls into the X4 C-API for buy/sell limits & trade rules
t/
  0001-l044.xml     English UI texts (page id 55701)
  0001-l049.xml     German UI texts (page id 55701)
```

---

## Why MD and Lua Together?

The X4 Mission Director (MD) language can read all ware-related information but
**cannot set** buy/sell limits, trade-rule overrides, or storage allocations.
Those functions live in the C++ engine and are exposed only through the Lua FFI.

The sync therefore uses a two-layer approach:

1. **MD** computes what the new values should be and writes parameters to the
   `player.entity` blackboard.
2. **MD** raises a `DN.Sync` event via `AddUITriggeredEvent`.
3. **`dn_sync.lua`** handles the event, reads the parameters from the blackboard,
   walks the Reference DC's trade wares, and writes the scaled values to each
   target DC via the FFI.

---

## MD ↔ Lua Data Flow

```
MD (dn_core.xml)
  └─ SetNPCBlackboard(player, "$dn_sync_request", { dcs=..., ref=..., ... })
  └─ AddUITriggeredEvent("DN", "Sync")
        │
        ▼
Lua (dn_sync.lua)
  └─ RegisterEvent("DN.Sync", onSync)
  └─ GetNPCBlackboard(player, "$dn_sync_request")
  └─ SetContainerBuyLimitOverride(station, ware, units)
  └─ SetContainerSellLimitOverride(station, ware, units)
  └─ SetContainerTradeRule(station, ware, rule)
```

Blackboard tables passed from MD to Lua use keys **without** the `$` prefix
(the MD parser adds `$` when reading MD variables, but the Lua side sees the
raw table keys).

---

## Ware-Sync Phase Machine

The Ware-Sync used to run as a single monolithic loop, which caused a visible
micro-stutter on large networks. It is now a **multi-frame phase machine**: the
work is split into phases and time-sliced across frames so no single frame does
too much.

- **Phases** — `Start → Prices → DC` (the DC phase then feeds the downstream
  Collector/Sell loops). The current phase is held in `global.$dn_sync_phase`;
  each phase re-enters the dispatcher `DN_Do_Sync` via `signal_cue DN_Sync_Next`
  (a 1 ms relay). Work is chunked per frame: the price phase processes ~1 ware
  per frame, the DC phase a handful of tasks per DC per frame, the demand scan a
  few factories per frame.
- **Single-flight** — only one cycle runs at a time; a watchdog discards a hung
  cycle. `DN_Sync_Request` is the sole entry point (timer, force, and loop all
  funnel through it).
- **Double-buffering** — each phase fills a private build buffer (`$dn_sb_*`)
  across its frames, then atomically swaps it into the live global at phase end.
  Consumers therefore always read a *complete* table, never a half-built one.
- **Reach cache** — the galaxy is scanned once per cycle; each DC's reach (in-range
  NPC stations + max jump count) is cached and refreshed every 3rd cycle, or
  immediately when marked dirty (DC add/remove, force-sync, save-load).
- **Managed prices (festpreise)** — computed in the Prices phase and pushed to
  Lua via `$DN_ManagedPrices` + the `$dn_manage_prices` flag. `dn_sync.lua` sets
  each DC station's local buy/sell price with the **exe-injected bare global**
  `SetContainerWarePriceOverride` (NOT `ffi.C.*`, which is "restricted" under
  Protected UI mode). Overrides DN set are tracked in `$dn_saved_price_overrides`
  and reconciled every cycle, so disabling the feature (or a ware leaving the
  network) clears exactly DN's own overrides — the player's manual prices are
  left untouched.
- **String table-key rule** — a string used as a table key pushed to Lua must be
  a `$`-prefixed identifier (`.{'$' + $id}`); the Lua side strips the `$`. A bare
  string key is rejected by X4 9.x (`Failed to set table[]`).

### Known trade-offs (multi-frame timing)

Because the work is spread across frames, a few caches update at slightly
different phase boundaries. All are **transient and self-correct on the next
cycle** — accepted as the cost of eliminating the stutter:

- **Torn price/routing caches** — `best_sell_dc` and `managed_prices` go live at
  the end of the Prices phase, while `sell_pull` / `sell_best` swap at the end of
  the DC phase. The concurrent Collector/Sell loop can briefly see a mix of new
  and old values → momentarily sub-optimal surplus routing during the sync window.
- **Reach staleness on skill-up** — a DC manager's trade-skill level-up changes
  its jump range but is not a cache-invalidation trigger; newly-reachable stations
  are picked up within ≤3 cycles (at the next periodic reach refresh).
- **Mid-sync festpreise toggle** — toggling managed prices off *while* a sync is
  already walking its phases can leave a one-cycle split state (global prices were
  already computed and pushed; local-price DCs processed after the toggle are
  skipped). Fully honored on the next cycle.

---

## Persistence

All persistent state lives on `player.entity`, which is saved with the game.
Ship roles are stored there too, as a pair of parallel flat lists
(`$dn_saved_role_ships` + `$dn_saved_role_kinds`) written by `DN_Save_State`
after every (un)assignment. On load, `DN_Init` rebuilds the in-session role
table `global.$dn_ship_roles` from them.

> **Why not tag the ship?** An MD `$var` on a ship component (`$ship.$dn_role`)
> does **not** persist (0 occurrences in the savegame) and cannot even be
> written for a just-loaded or out-of-sector ship. A per-ship tag is also not
> enumerable — the orphan-cleanup loop needs `global.$dn_ship_roles.keys` to
> iterate all roled ships. A legacy `$ship.pilot.$dn_role` tag from old saves is
> read once at init for one-time migration only.

### player.entity blackboard keys

| Key | Type | Purpose |
|---|---|---|
| `$dn_saved_dcs` | list | Full DC list |
| `$dn_saved_ref_dc` | station | Reference DC |
| `$dn_saved_prio_dcs` | list | Priority DCs |
| `$dn_saved_role_ships` | list | Ship refs with a DN role (parallel to `$dn_saved_role_kinds`) |
| `$dn_saved_role_kinds` | list | Role kind (`transport`/`sell`) per entry in `$dn_saved_role_ships` |
| `$dn_saved_template_refs` | list | *Legacy* — template source stations. No longer written since v127; kept in existing saves for one-time migration by the `station_templates` mod. |
| `$dn_saved_template_pairs` | list | *Legacy* — member/source pairs. Same migration note as above. |
| `$dn_saved_sync_interval` | number | Ware-Sync interval override (seconds) |
| `$dn_saved_collect_interval` | number | Collector / Sell interval override (seconds) |
| `$dn_saved_prio_min` | number | Min fill threshold override |
| `$dn_saved_prio_max` | number | Max fill (Priority) threshold override |
| `$dn_saved_dc_delta_min` | number | DC ↔ DC minimum fill delta override |
| `$dn_saved_prio_base_buildstorage` | number | Base priority — build-storage destinations |
| `$dn_saved_prio_base_factory` | number | Base priority — factory resource destinations |
| `$dn_saved_prio_base_dc` | number | Base priority — DC destinations |
| `$dn_saved_prio_stage_delta` | number | Per-stage adjustment value (δ) |
| `$dn_saved_debug_level` | number | Debug verbosity (0–3) |
| `$dn_saved_park_mode` | string | Idle parking mode (`near` / `docked`) |
| `$dn_saved_autoconfig_max_pct` | number | Auto-config: max cargo share per ware (default 0.15) |
| `$dn_saved_autoconfig_in_loop` | number | Auto-config: run in sync loop (0/1) |
| `$dn_saved_autoconfig_all_wares` | number | Ware-selection mode (0=economy, 1=+drones, 2=all, 3=+drones+build parts) |
| `$dn_saved_manage_prices` | number | Managed-prices (festpreise) feature toggle (0/1) |
| `$dn_saved_price_overrides` | table | Per-DC record of the buy/sell price overrides DN has set (`{["dc"..id] = {["ware\|B"]=true, …}}`), so they can be cleared precisely when the feature is disabled or a ware leaves the network. The player's own manual prices are never tracked or touched. |
| `$dn_network_trade` | table | Per-ware sell/buy thresholds and one-shot quantities for the Network Trade UI |

### Legacy ship-pilot key (migration only)

| Key | Values | Purpose |
|---|---|---|
| `$ship.pilot.$dn_role` | `transport` / `sell` | *Legacy* — the original per-pilot role tag. Read once at `DN_Init` to migrate old saves into the flat lists, then removed. Not written any more. |

---

## Localisation

Menu labels use `{55701, N}` t-file lookups. Exceptions (German only so far): both Lua
tabs and the settings tooltips in `dn_menu.xml`. Apart from these, no hard-coded text
in MD scripts. Both English (`l044`) and German (`l049`) resources are complete.

To add a new language: copy either t-file, adjust the `<language id="">` attribute,
and translate the strings. Pull requests are welcome.

---

## Interact-Menu Architecture

The interact-menu group is registered via `sn_mod_support_apis`
(Interact Menu API). The group is named *Distribution Network* and all actions
appear as a sub-menu when `kuertee_ui_extensions` is active.

When `kuertee_ui_extensions` is not active, all DN actions appear as individual
entries in the flat *Custom Actions* list.

---

## Debug Logging

Set *Debug level* ≥ 1 in the settings to enable log output.

Lua: `DebugError("[DN][tag] message")` — written to the game's `debuglog.log`.
MD: `<debug_text text="..." filter="error"/>` — same log file.

The log file is at `Documents/Egosoft/X4/<profile_id>/debuglog.log` and is
overwritten each session — save a copy before closing the game if you need
to keep it.

---

*Next: [Compatibility](compatibility.md) — known-compatible mods and limitations.*
