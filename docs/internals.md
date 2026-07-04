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

## Persistence

All persistent state lives on `player.entity`, which is saved with the game.
Ship roles are stored on each ship's pilot object (`$dn_role`) so they survive
save/load cycles.

### player.entity blackboard keys

| Key | Type | Purpose |
|---|---|---|
| `$dn_saved_dcs` | list | Full DC list |
| `$dn_saved_ref_dc` | station | Reference DC |
| `$dn_saved_prio_dcs` | list | Priority DCs |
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
| `$dn_network_trade` | table | Per-ware sell/buy thresholds and one-shot quantities for the Network Trade UI |

### Ship pilot keys

| Key | Values | Purpose |
|---|---|---|
| `$dn_role` | `transport` / `sell` / `null` | The ship's current DN role |

---

## Localisation

All player-visible strings use `{55701, N}` t-file lookups — no hard-coded text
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
