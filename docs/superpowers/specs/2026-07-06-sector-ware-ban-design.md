# Sector Ware Ban — Design Spec

> **⚠ PIVOT (2026-07-08, in-game-driven):** §2/§3/§6 below describe an MD-precompute
> (`DN_Compute_Banned_Wares` + `global.$dn_banned_by_dc`) iterating `$dn_network_trade` keys.
> That was implemented, tested, and **reverted** — the scope was wrong (only NetTrade-configured
> wares were checked, so a genuinely banned ware like spacefuel that isn't NetTrade-configured
> read as "0 banned"). **Replaced by a native-Lua design:** illegality is checked in
> `ui/dn_sync.lua syncDC` over each DC's real ware set via the vanilla map-menu chain —
> `station.zoneid → zone.policefaction → IsWareIllegalTo(ware,"player",pf)` (licence-aware).
> MD only mirrors the global flag to the blackboard. §1, §4, §5, §7, §8 still hold; §2/§3/§6 are
> superseded by that mechanism. See memory `dn-sector-ware-ban` for the authoritative current design.

**Status:** SPEC (ready for implementation planning)
**Date:** 2026-07-06
**Mod:** `dn_distribution_network` (target version bump: v132 / 1.3.0 — new feature)

## 1. Summary

A **global, toggleable** option: *"Respect sector ware bans"* (default **OFF**). When ON, a
Distribution Center (DC) whose sector forbids a ware will not participate in that ware's DN
economy:

- The DC makes **no buy offer** for the banned ware (does not request it).
- The DC **reserves no storage** for the banned ware — **unless stock is already present**.
- The DC's **own surplus-traders** (sell role) do **not** haul the banned ware to NPC buyers.
- The DC's **own collectors/distributors** do **not** bring the banned ware into the DC.
- **All other wares are untouched.**

**Deliberate emergent behaviour (wanted):** existing banned stock is **not frozen forever**.
Collectors of *other* DCs within range may pull the banned stock out of the banned DC and bring
it to their own DC **iff the ware is legal there**. The network thus relocates contraband to a
legal sector on its own. Gaps in the DC network for banned wares are expected and acceptable —
that is exactly why the feature is opt-in.

**Worked example:** Spacefuel (`spacefuel`) is illegal in *Zweiter Kontakt II Unruheherd*. With
the feature ON, the DC there makes no spacefuel buy/sell offer to NPCs via its own traders,
reserves no spacefuel storage (unless it already holds some), and its collectors won't fetch
spacefuel. A DC in a spacefuel-legal sector may still drain the existing spacefuel from it.

## 2. Legality detection (engine-native, vanilla-proven)

X4 models ware illegality **per faction (jurisdiction)**, and a sector's law is its police
faction. The authoritative vanilla pattern is `aiscripts/trade.find.commander.xml:535`, which
discards an NPC trade when:

```
$ware.illegalto.{ $offer.owner.zone.policefaction }.{ $trader.owner }
```

**DN adopts the same test**, licence-aware (user decision: *"Lizenz-bewusst"*):

```
isBanned(ware W, DC) := W.illegalto.{ DC.zone.policefaction }.{ player }
```

- `DC.zone.policefaction` — police faction of the DC's **zone** (vanilla uses zone, not sector;
  `scriptproperties.xml:1333`). Sector-level `policefaction` also exists (`:1324`) as a fallback.
- `.{player}` — **takes the player's licences into account** (`scriptproperties.xml:1949-1950`).
  If the player holds a licence that legalises W in that jurisdiction, W is **not** banned.
- **`policefaction` may be null** (unowned/contested sectors). `null` police faction ⇒
  **nothing is banned** there (the `illegalto.{null}` lookup is treated as "not banned").

**Scope of "wares":** only wares DN is configured to move — the keys of `global.$dn_network_trade`
(the NetTrade config table). Checking non-configured wares has no effect and wastes cycles.

## 3. Why the three flows separate cleanly (architecture linchpin)

DN moves **all** cargo via native trade orders against trade **offers**:
`create_trade_order object=$ship tradeoffer=$offer amount=…` (`md/dn_core.xml:3420`). DN wraps
its DCs in a **closed trade rule** (player-whitelist, *"Tausch nicht mit anderen"*), so NPCs
never trade at DC internals — only player ships (collectors + surplus-traders) do.

This gives three distinguishable flows for one ware at one DC, all keyed off the **container
buy/sell limits** plus the **per-role ship dispatch loops**:

| Flow | Mechanism | Ban action |
|------|-----------|------------|
| DC **acquires** W (buys from factory/NPC/network) | container **buy** offer/limit | set buy limit **0** |
| DC **reserves storage** for W | `SetContainerBuyLimitOverride` + stock-override | **no reserve** unless `cargo.{W}.count > 0` |
| DC's **surplus-traders** sell W to NPC | `DN_Do_Sell` dispatch picks ships + wares | **skip W** for traders homed at this DC |
| DC's **collectors** bring W in | `DN_Do_Collect` scoring picks target DC + ware | **skip W** as a delivery **target** at this DC |
| **Other** DC's collectors drain W out | same collect loop, target = the *other* (legal) DC | **left enabled** — this is the wanted drain |

**Crucial:** the DC's **sell offer for W is left OPEN** (not forced to 0). That offer is what lets
other DCs' collectors *buy W out* of the banned DC. NPCs still can't touch it (closed rule), and
the banned DC's *own* traders are suppressed at the **dispatch** level, not the offer level.
Forcing the sell limit to 0 would wrongly block the wanted drain.

## 4. Semantics per (DC, ware W) when feature ON and `isBanned(W, DC)`

1. **Buy limit → 0** (`SetContainerBuyLimitOverride(id, W, 0)`) — no acquisition, no request.
2. **Storage reserve → none new.** If `cargo.{W}.count > 0`, leave existing stock/limits alone
   (don't clear what's there); if `count == 0`, do **not** create a storage override for W.
3. **Sell limit → unchanged** (normal DN surplus logic) — keeps existing stock drainable by the
   network. (If `count == 0` there is nothing to sell anyway.)
4. **Surplus-trader dispatch (`DN_Do_Sell`):** a ship with `$dn_role == 'sell'` homed at this DC
   must **skip** W (never load W to sell to NPC).
5. **Collector dispatch (`DN_Do_Collect`):** W must not be scored/chosen as a **delivery to this
   DC**. (Because DN collectors deliver to their *home* DC, this simultaneously means a collector
   homed here won't load W — while a collector homed at a *legal* DC still may, draining this DC.)

When feature **OFF** (default) or `not isBanned`: **no change** — all overrides recompute to
normal on the next sync.

## 5. Global option (UI + persistence)

- Global var `global.$dn_respect_sector_bans` (`0`/`1`, default `0`).
- Default set in `DN_Init` (model on `global.$dn_tag_ships`, `md/dn_core.xml:113`).
- Persist to `player.entity.$dn_saved_respect_sector_bans`; load in the init/load path
  (model on `$dn_saved_tag_ships`, `md/dn_core.xml:209`) and write in `DN_Save_State`.
- Toggle cue `DN_Toggle_Sector_Bans` (model on the existing global toggles
  `DN_Toggle_Local_Prices` / `DN_Toggle_AutoConfig`), which flips the var, writes state, and
  forces a resync so overrides recompute immediately.
- Options-menu checkbox in the DN options page (`md/dn_menu.xml`, Simple_Menu_API
  `Register_Options_Menu`), same row/checkbox idiom as the other global options.
- New t-strings on page 55701 (label + mouseover), EN (`0001.xml`, `0001-l044.xml`) and DE
  (`0001-l049.xml`). Free id range 134+ (132/133 used by v129).

## 6. MD → Lua plumbing for the banned set

Illegality (`illegalto`) is an **MD** property; the buy/storage overrides live in **Lua**
(`ui/dn_sync.lua`). Compute the banned set in MD and pass it to Lua exactly like the existing
`lockedWares` set (`syncDC(..., lockedWares, ...)`, `ui/dn_sync.lua:268`):

- MD builds, per DC, `bannedWares = table[ "$"+W.id → true ]` for each configured W with
  `isBanned(W, DC)`, and passes it into the sync call for that DC (new `bannedWares` param,
  parallel to `lockedWares`).
- **Cache by police faction**, not by DC: all DCs sharing a jurisdiction share a banned set.
  Recompute only when the feature is ON; when OFF, pass an empty/nil set (Lua treats nil as
  "nothing banned", mirroring `isWareLocked`'s nil-guard at `ui/dn_sync.lua:260-263`).
- Lua `syncDC`: for a banned W → force buy limit 0 and skip the storage override unless
  `cargo.{W}.count > 0`; **do not** alter the sell path.

The MD-side banned set (or a per-DC ref-keyed global `global.$dn_banned_by_dc`) is **also** read
by `DN_Do_Sell` and `DN_Do_Collect` so the two dispatch guards use the same source of truth.

## 7. Non-goals / out of scope

- Non-DC player stations (factories, wharves, build storage) are **unaffected** — the ban is a
  DC/DN-network concept, per the user's framing ("DC Stationen").
- No change to NPC behaviour, police, or the actual legality of wares — DN only declines to
  *participate*; it never makes a ware legal/illegal.
- No retroactive dumping/jettison of banned stock. Existing stock leaves only via the natural
  network drain to a legal DC (or the player removing it manually).
- No per-DC or per-ware override of the global switch (YAGNI — one global toggle only).

## 8. Open verifications (must be checked in-game — see plan)

- **V1** `W.illegalto.{DC.zone.policefaction}.{player}` returns true for spacefuel in *Zweiter
  Kontakt II Unruheherd* and false in a spacefuel-legal sector (validates the whole detector).
- **V2** Buy offer for the banned ware disappears; storage reservation not created; existing
  stock retained.
- **V3** Own surplus-traders stop hauling the banned ware; own collectors stop delivering it in.
- **V4** A legal DC's collectors **do** drain existing banned stock (the wanted emergent drain),
  and stop once it's a spacefuel-legal target with demand.
- **V5** Toggling the option OFF restores full normal behaviour on the next sync; ON/OFF persists
  across save/load.
- **V6** `policefaction == null` sector ⇒ nothing banned (no spurious suppression).
- **V7** Performance: per-DC banned-set computation is cached by police faction; no measurable
  sync-loop spike with many DCs.
```
