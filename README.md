# Distribution Network

**Version 1.0.2** &nbsp;·&nbsp; X4 Foundations 9.x &nbsp;·&nbsp; Author: Rumo von Zamonien

An automation mod for X4 Foundations that turns your stations into a self-managing
logistics network. Mark stations as *Distribution Centers*, synchronise trade settings
from a single reference station, and let assigned freighters do the rest of the work.

---

## What it does

* **Synchronise ware settings** (buy / sell limits, storage allocation) across all your
  Distribution Centers from one reference station &mdash; configure once, apply
  everywhere.
* **Move goods automatically** between your DCs, factories, mines and build storage
  using subordinated *Collector / Distributor* ships.
* **Trade with NPCs** when you have surplus, using *Surplus Trader* ships that sell
  excess stock and buy back wares your network actually needs.
* **Respect station-manager range** &mdash; ships only operate within the
  Management-skill jump range of their DC, matching how vanilla traders behave.
* **Templates for non-DC stations** &mdash; copy trade settings between similar
  stations (e.g. several mining outposts) without making them part of the DC network.

The mod adds a *Distribution Network* group to the right-click *Custom Actions* menu
and a configuration page under *Settings &rarr; Extension Options*.

---

## Core concepts

### Distribution Center (DC)
Any player station you mark via the interact menu. A DC participates in the
ware-sync system and can have *Collector / Distributor* and *Surplus Trader* ships
assigned to it (as subordinates).

When a station becomes a DC, the mod automatically sets its global trade rule to
*"Do not trade with others"*. This keeps NPC traders away and leaves trading to
your own ships.

### Reference DC (Ref-DC)
The single station that holds the *master* trade settings. Whenever the sync runs,
the Reference DC's per-ware settings (buyable / sellable, limit percentages, trade
rules) are copied to every other DC, with limits rescaled to each DC's storage
capacity.

Setting a station as Ref-DC automatically marks it as a DC as well.

### Priority DC / Wharf (Prio-DC)
A DC that should be **kept fuller** than ordinary DCs. Useful for wharfs, shipyards,
HQ etc. that depend on a high stockpile.

Two fill thresholds (set in the global settings) control behaviour:

| Threshold | Default | Effect |
|---|---|---|
| `Min fill` | 20 % | Every DC is topped up to this level first |
| `Max fill (Priority)` | 80 % | Prio-DCs keep being supplied up to this level; normal DCs stop at the same level too but with lower priority |
| `DC&harr;DC minimum delta` | 10 % | DC-to-DC transfers only happen when the fill-level difference exceeds this threshold &mdash; prevents wares from constantly sloshing back and forth between DCs that hover around similar fill percentages. Factory&rarr;DC and Mine&rarr;DC are unaffected (any positive delta still works). |

### Priority tiers (Collector loop)
Trade prioritisation uses a **fully configurable five-stage system** that adapts to
each destination's current fill level. Three base values (Build-storage, Factory,
DC) and one common per-stage delta let you tune how aggressively the network
responds to shortages.

**Per-stage formula:** `prio = base + (2 - stage_index) * delta`

| Stage | Index | Adjustment |
|---|---|---|
| Kritisch (critical) | 0 | base **+ 2&middot;&delta;** |
| Niedrig (low) | 1 | base **+ &delta;** |
| Normal | 2 | base |
| Gut (good) | 3 | base **&minus; &delta;** |
| Fast voll (almost full) | 4 | base **&minus; 2&middot;&delta;** |

**Stage thresholds:**

| Destination type | Thresholds | Skip rule |
|---|---|---|
| **Build-storage** | flat priority, no stages | n/a |
| **Factory** (resource) | 10 %, 30 %, 60 %, 80 % of buffer | none (negative priorities are dropped) |
| **DC (normal)** | `prio_min/2`, `prio_min`, mid-point, `prio_max` | skip at stage Normal+ (i.e. fill &geq; `prio_min`) |
| **DC (Priority)** | same boundaries | skip at FastVoll (i.e. fill &geq; `prio_max`) |

For DCs the boundary between Niedrig and Normal is the user-set **Min fill** (default 20 %),
and the boundary between Gut and FastVoll is the user-set **Max fill (Priority)**
(default 80 %).

**Example** (sliders set to *Build-storage 90, Factory 65, DC 40, Stage delta 30*):

| Situation | Calculation | Priority |
|---|---|---|
| Build-storage trade | flat | 90 |
| Factory with 5 % silicon (Kritisch) | 65 + 2&middot;30 | **125** &mdash; beats build-storage |
| Factory with 20 % silicon (Niedrig) | 65 + 30 | 95 |
| Factory with 50 % silicon (Normal) | 65 | 65 |
| Priority DC at 10 % (Low) | 40 + 30 | 70 |
| Priority DC at 60 % (Good) | 40 &minus; 30 | 10 |

**Random jitter** of 0&ndash;0.999 is added on top of every score so ties are
broken **randomly** &mdash; this spreads the workload across wares instead of
always picking the first ware with a given priority.

Final selection score &equiv; `priority / (jumps + 1) + jitter`. Closer
destinations win for equal priority, ties are broken randomly.

### Ship roles
Both roles only apply to ships that are subordinated to a DC (commander == DC).

| Role | Behaviour |
|---|---|
| **Collector / Distributor** (`transport`) | Internal logistics. Moves goods between your own stations following the priority rules. |
| **Surplus Trader** (`sell`) | External trade. Sells DC surplus to NPC stations and buys wares your network needs from NPC sellers, within the DC manager's jump range. |
| *None* | Ship is left alone &mdash; no orders are created or modified. |

**Multi-ware trips:** Once a primary trade is assigned to a ship, the mod
greedily fills the remaining cargo space with up to **3 additional wares**
that share the same source/destination AND transport class (solid/liquid/
container). The order queue is built in two phases &mdash; **all buys first
at the source, then all sells at the destination** &mdash; so the ship docks
once at the source, loads everything, flies once to the destination and
unloads everything (Galaxy Trader MK4 pattern). A gas trader carrying
Helium can now also pick up Methane and Hydrogen on the same trip instead
of needing three separate runs.

Both DN roles share a common idle / parking order (`dn_collect`) that activates as
the ship's default. While docked or waiting, the ship stays available to be picked
up by the next Collector or Sell loop.

**Active "go home" order:** In addition to the default parking script, the
Collector and Sell loops now actively queue a vanilla `MoveWait` (near mode) or
`DockAt` (docked mode) order on idle ships that are not in the DC's sector.
This works around the X4 attention-system quirk where default orders sometimes
don't fire reliably for ships sitting alone in faraway sectors &mdash; the order
shows up explicitly in the ship's command queue and gets honoured by the engine.

#### Idle parking mode
Configurable in the global settings under *Ship park behaviour*:

| Mode | Effect |
|---|---|
| **Keep in DC sector** *(near)* | Default. The ship undocks from anywhere else and flies to the DC's sector, but does **not** dock. Fastest re-deployment, no traffic on the DC's pier. |
| **Dock at DC** *(docked)* | The ship docks at its commander DC and stays there until a new trade order is queued. Best for cluttered sectors or RP/visual reasons. |

Both Collector/Distributor and Surplus Trader ships honour this setting.

### Manager range (jump radius)
The number of jumps a DC's ships are willing to travel depends on the DC manager's
**Management** skill. X4 stores skills as integer values 0&ndash;15; the mod maps:

```
max_jumps = max(1, skill / 3)
```

| Stars | Skill | Max jumps |
|---|---|---|
| 0&ndash;1&nbsp;&#9733; | 0&ndash;3 | 1 |
| 2&nbsp;&#9733; | 6 | 2 |
| 3&nbsp;&#9733; | 9 | 3 |
| 4&nbsp;&#9733; | 12 | **4** |
| 5&nbsp;&#9733; | 15 | 5 |

Both Collector and Surplus loops respect this range &mdash; sources, destinations
and NPC stations outside the manager's reach are skipped.

### Auto-Configure (smart defaults for the Ref-DC)
Setting up a fresh empire and don't want to click through every ware on your
Reference DC? Use the auto-configuration action.

**Trigger:** Right-click your Reference DC and pick *Custom Actions &rarr;
Distribution Network &rarr; "DN: Auto-Konfiguration anwenden"*.

**What it does:**

1. Walks every player station and build-storage in the galaxy and counts how
   many of them *produce* each ware versus how many *consume* it. Active
   `buildtasks` (build storage and HQ research queues) are explicitly included
   so wares needed for ongoing builds/research are part of the economy stats.
2. Depending on the *Ware selection* mode (see below), adds additional wares
   from the X4 ware database via `C.GetWares`.
3. For every ware in the resulting set: enables buy + sell on the Ref-DC and
   computes a per-ware weight using
   `weight = 1 + prod_count*2 + max(0, prod_count - cons_count)*3`
   &mdash; surplus wares (more producers than consumers) get the highest weight.
   Wares from non-economy sources start with `prod=0, cons=0` so they still get
   the base weight of 1 but won't outrank actively-traded economy wares.
4. Groups wares by transport type (solid / liquid / container) and allocates
   the DC's storage proportionally to weight.
5. Caps each individual ware at a configurable percentage of its transport
   group's volume (default **15 %**) so no single ware can monopolise the
   warehouse.
6. Sets buy-limit = full stock allocation and sell-limit = 0 (mod-managed
   internal distribution); the normal ware-sync then propagates these to all
   other DCs proportionally.

**Ware selection** *(global setting &rarr; "Ware-Auswahl")*:

| Mode | Wares included |
|---|---|
| **Economy only** (`Nur Wirtschaft`) | Strict mode &mdash; only wares your own stations actually produce or consume, plus everything pulled in by active `buildtasks` (build storage / HQ research). No tag-based extras at all. |
| **Economy + drones** (`Wirtschaft + Drohnen`) *(default)* | The strict economy set above plus all wares tagged `drone` so stations losing drones get re-stocked automatically. |
| **Economy + drones + build parts** (`Wirtschaft + Drohnen + Bauteile`) | Economy + drones + all wares tagged `buildsupply` (claytronics, hull parts, engine parts, plasma conductors, etc.). Pre-stocks build components even before any active build task is queued, so the first module construction can start immediately. |
| **All wares** (`Alle Waren handeln`) | Everything `C.GetWares("")` returns, minus engine-internal categories (`missiononly`, `noplayerblueprint`, `buildmodule`, `ship`, `inventory`). Use this if you want one big universal warehouse instead of an economy-targeted setup. |

**Cleanup on mode change:** Every auto-configure run compares the DC's current
`tradewares` against the new target set and calls `RemoveTradeWare` on anything
no longer wanted. Switching from *All wares* back to *Economy only* therefore
prunes the previously added wares on the next configure run.

**Storage allocation note:** X4 keeps `SetContainerStockLimitOverride` behind a
sandbox barrier when called from MD-event Lua handlers. Instead of reserving a
hard storage slice per ware, the mod uses the ware's **buy-limit** as the
de-facto stock target &mdash; X4's automatic cargo allocator then assigns
physical storage proportionally to those limits.

**Continuous mode:** Toggle *Settings &rarr; Auto-Konfiguration (Smart Defaults)
&rarr; Im Sync-Loop &rarr; An* to have the auto-configuration re-run on the
Ref-DC at the start of every ware-sync cycle. Useful while your economy is
growing &mdash; new mines / factories are picked up automatically.

The cap threshold is a slider under the same settings section
(*Max-Anteil pro Ware*), 5 % &ndash; 50 %.

### Templates (non-DC stations)
A lightweight version of the DC sync for groups of similar non-DC stations
(typical use-case: several mining outposts that should all carry the same wares /
limits).

**Workflow** &mdash; right-click any **non-DC** player station and use the
*Distribution Network* sub-menu:

| Menu item | Effect |
|---|---|
| *DN: Als Template-Quelle speichern* | Marks the station as a template source. The station's own name is reused as the template name. |
| *DN: Template-Quelle entfernen* | Removes the template-source status. All member assignments to this source are dropped. |
| *DN: Template "X" zuweisen* | Shown once per existing template source. Assigns the right-clicked station to template *X*. |
| *DN: Template-Zuweisung entfernen (X)* | Removes the assignment of the right-clicked station from its current template. |

On every ware-sync cycle, each template source's trade settings are copied to its
assigned members exactly the same way DC settings are copied: limits are rescaled
to the target station's storage so each station ends up with a proportional setup.

Templates are completely independent of the DC system. Member stations do **not**
become DCs, are not affected by the *Do not trade with others* rule, and have no
ship-role logic attached. Marking a station as DC automatically removes any
template-membership or template-source role it had.

---

## Setup (quick start)

1. **Install dependency** &mdash; `sn_mod_support_apis` (Steam Workshop ID
   `ws_2042901274`). The kuertee UI extensions mod is optional but improves how the
   custom interact-menu group is displayed.
2. **Load your save**. Open the right-click menu on a station you want as your main
   warehouse and choose *Custom Actions &rarr; Distribution Network &rarr;
   Als Referenz-DC festlegen*.
3. **Tune your reference station's trade settings** in vanilla (buy / sell limits,
   trade rules per ware) &mdash; this becomes your master template.
4. **Mark additional DCs** the same way (without the *Reference* step).
5. **Mark wharfs / shipyards / HQ as Prio-DC** if you want them prioritised.
6. **Assign ships as subordinates** of any DC station, then right-click each ship and
   choose *Custom Actions &rarr; Distribution Network &rarr; Sammler/Verteiler*
   (Collector/Distributor) or *Ueberschuss-Haendler* (Surplus Trader) for NPC
   trading.
7. **Open the DN options menu** (*Settings &rarr; Extension Options &rarr;
   Distribution Network*) to adjust intervals and thresholds.

---

## Loops & intervals

| Loop | Default | What it does |
|---|---|---|
| **Monitor** | 60 s | Removes destroyed DCs from the registry |
| **Ware-Sync** | 300 s | Copies Ref-DC settings to all DCs (and templates) via Lua |
| **Collect** | 90 s | Assigns internal trade orders to idle Collector ships |
| **Sell-Loop** | 90 s (shares Collect interval) | Assigns NPC trade orders to idle Surplus Traders |

All intervals can be changed in the options menu. Manual triggers are also available
through the menu actions *Run ware sync now* and *Run freighter loop now*.

---

## Internals

### Architecture

```
md/
  dn_core.xml       Persistent state, loops, action cues, ship-order logic
  dn_menu.xml       Global options menu (sn_simple_menu_api)
  dn_interact.xml   Right-click interact-menu group (sn_simple_menu_api)
aiscripts/
  order.dn.collect.xml   Parking order for idle Collector ships
ui/
  dn_sync.lua       FFI calls into X4 C-API for buy / sell limits & trade rules
t/
  0001-l044.xml     English UI texts
  0001-l049.xml     German UI texts
```

### Why both MD and Lua?

The X4 Mission Director language can read all ware-related information but cannot
*set* buy / sell limits, trade-rule overrides or storage allocations &mdash; those
functions live only in the C++ engine, exposed through Lua FFI. The sync therefore:

1. MD writes the DC list + sync parameters into `player.entity` blackboard.
2. MD raises a `DN.Sync` Lua event.
3. `dn_sync.lua` reads the request, walks the wares of the Ref-DC, and writes the
   scaled values onto each target DC via `SetContainerBuyLimitOverride`,
   `SetContainerSellLimitOverride`, `SetContainerTradeRule`, etc.

### Persistence

All persistent state lives on `player.entity` (which is saved with the game):

| Key | Purpose |
|---|---|
| `$dn_saved_dcs` | Full DC list |
| `$dn_saved_ref_dc` | Reference DC |
| `$dn_saved_prio_dcs` | Priority DCs |
| `$dn_saved_template_refs` | Template source stations |
| `$dn_saved_template_assignments` | Map: member-station &rarr; template-ref |
| `$dn_saved_sync_interval` | Override Sync interval |
| `$dn_saved_collect_interval` | Override Collector / Sell interval |
| `$dn_saved_prio_min` / `$dn_saved_prio_max` | Threshold overrides |
| `$dn_saved_dc_delta_min` | DC&harr;DC minimum fill-level delta |
| `$dn_saved_prio_base_buildstorage` | Base priority for build-storage destinations |
| `$dn_saved_prio_base_factory` | Base priority for factory resource destinations |
| `$dn_saved_prio_base_dc` | Base priority for DC destinations |
| `$dn_saved_prio_stage_delta` | Per-stage adjustment value (&delta;) for the 5-stage system |
| `$dn_saved_debug_level` | Debug verbosity (0&ndash;3) |
| `$dn_saved_park_mode` | Idle parking mode (`near` / `docked`) |
| `$dn_saved_autoconfig_max_pct` | Auto-config: max cargo share per ware (default 0.15) |
| `$dn_saved_autoconfig_in_loop` | Auto-config: run on every sync cycle (0/1) |
| `$dn_saved_autoconfig_all_wares` | Auto-config ware-selection mode: 0=economy only, 1=+drones, 2=all wares, 3=+drones+build parts |

Ship roles are stored on each ship's pilot (`$dn_role`) so they survive saves.

---

## Compatibility

* **Required:** `sn_mod_support_apis` (Simple Menu API, Interact Menu API)
* **Recommended:** `kuertee_ui_extensions` &mdash; gives the *Custom Actions Group*
  feature so all DN actions appear as a sub-menu rather than scattered in the main
  list.
* **Safe alongside:** Galaxy Trader, Warehouse Fleets, Custom Tabs, Station
  Production Overview, etc. The DN ships use a dedicated `dn_collect` order ID and
  do not interfere with other trading mods' orders.

---

## Known limitations / behaviour notes

* `dn_collect` is the parking / fallback order. While a ship is parked it appears
  as *DN: Sammler/Verteiler* in its order queue. The top-priority order is always
  the next concrete trade leg (buy at source, deliver to destination), which X4
  prepends in front of the parking order automatically.
* The mod sets stations to *"Do not trade with others"* on DC marking. If you
  un-mark a station as DC, the mod does **not** reset that flag &mdash; you can
  re-enable NPC trade manually if you want.
* X4 NPC station-manager skill (Management) progresses very slowly in vanilla.
  Trade orders created via `create_trade_order` from this mod count towards station
  experience the same way as vanilla auto-trade does, but expect hours-to-days of
  game time before a skill star is gained. Set debug level &geq; 2 to log the
  current Management skill every cycle so you can verify progression yourself.

---

## Roadmap / ToDo

Open items &mdash; in no particular order:

### Bugs / open issues
- [ ] **`SetContainerNPCTrade` is sandbox-restricted** in the MD-event Lua context.
  As a result the automatic *"Do not trade with others"* policy on DC marking may
  silently fail on some setups. The interact-menu action exists but inherits the
  same restriction. Current workaround: set the policy manually in the station UI.
  Needs either a UI-event-driven dispatch or an alternative API.
- [ ] **DC&harr;DC minimum delta** still needs end-to-end verification with
  asymmetric DC sizes (small DC vs. very large Prio-DC).
- [ ] Sicherstellen das der minimale Schwellwert zum Verkaufen von waren auf DC'S immer mindestens den wert welcher Global als Schwellwert eingestellt ist, entspricht wenn die Waren an alle verkauft werden.

### Planned features
- [x] **`+Buildstorage parts` ware-selection mode** &mdash; implemented as
  mode 3 (*Economy + drones + build parts*). Calls `addWaresFromTag("drone")` +
  `addWaresFromTag("buildsupply")` in `onAutoConfigure`, exposed in the settings
  dropdown, persisted as `$dn_saved_autoconfig_all_wares = 3`.
- [ ] **Per-DC override of the Ware-selection mode** so a wharf-Prio-DC can run
  *All wares* while regional mining-DCs stay on *Economy only*.
- [ ] **Per-ship cargo statistics** in the interact menu: lifetime tonnage moved,
  last 10 trades, average jump distance. Useful to spot underused freighters.
- [x] **Sell-role tweak**: NPC buyers paying above the ware's average price now
  receive up to a **2&times; score boost**. Formula:
  `score = min(src, dst) * clamp(buyer_price / avg_price, 0.5, 2.0) / (dist + 1)`.
  Implemented in `dn_core.xml` (`$sprice_bias` block in the sell-offer loop).
- [ ] **Build-storage donor list**: allow a Prio-DC to *temporarily* serve a
  named build storage at higher priority while a specific module is queued.
- [~] **Buy/Sell UI** &mdash; the *Network Trade* page (`DN_Fill_NetTrade`) is
  complete: per-ware sell/buy thresholds (network fill %) and one-shot quantities
  are configurable and persisted in `$dn_network_trade`. The Phase-0 execution
  loop in `dn_core.xml` reads these thresholds and routes trades to the
  best-priced NPC station. Legacy surplus-trader sell-loop has been gated as
  well so external sales never happen below the configured `sell_pct` aggregated
  fill (and external buys never happen above `buy_pct` for DC destinations).
- [ ] **Mod-managed buy/sell prices on DCs** &mdash; instead of relying on the
  vanilla price economy, scan all NPC stations reachable from any DC and find
  the *cheapest seller* and *most expensive buyer* prices per ware. Set every
  DC's per-ware buy/sell price to those values &plusmn; a small margin
  (configurable, default &asymp; 5 %, to buffer against fluctuations). This
  makes our DCs automatically the best trade partners in the player network and
  causes the vanilla NPC trade-routing logic to favour them. Implementation
  needs Lua-side FFI (`SetContainerWareBuyPrice` / `SetContainerWareSellPrice`
  or equivalent &mdash; verify exact symbol). Periodic re-scan in the sync
  loop (every 5 min) with caching.
- [ ] **Trade-score priority for best-sell-price DC** &mdash; once
  *Mod-managed prices* is in place, give the DC whose sell-price is highest for
  a given ware a small score boost (e.g. +5..+10) in the collector phase so
  transports route preferentially to that DC. Priority must stay BELOW the
  factory-demand boost so factories still take precedence; closer to a
  tie-breaker than a hard preference.

### Polish / UX
- [x] Finish the localisation pass: all player-visible strings in `dn_menu.xml`
  and `dn_interact.xml` now use `{55701, N}` t-file lookups. Both English
  (l044) and German (l049) resources are complete.
- [x] In-game *Status* sub-menu summarising network health &mdash; idle/total
  Collectors and Traders per DC, average fill %, and a network-total summary row.
  Accessible via the main DN options menu (`&gt; Status`).
- [ ] Auto-detect *"manager skill changed"* and re-log new jump radius so the
  player notices star-up events that affect range.

### Investigations
- [ ] Confirm that `find_buy_offer` / `find_sell_offer` with
  `tradepartner=$ship` correctly honours per-ware sell-limit overrides on
  NPC stations (i.e. NPC won't sell below their configured reserve).
- [ ] Stress-test the multi-ware-trip pattern with >3 wares: is the cargo-room
  estimate `cargo.capacity.{transport}` accurate when secondary wares share
  the same physical bay but have different volumes?

---

## Translation

The mod ships with German (l049) and English (l044) text resources under page id
`55701`. All player-visible strings in both `dn_menu.xml` and `dn_interact.xml`
use `{55701, N}` t-file lookups &mdash; no hard-coded German text remains in the
MD scripts. Pull requests adding further languages are welcome: copy either t-file,
adjust the `<language id="">` attribute, and translate the strings.
