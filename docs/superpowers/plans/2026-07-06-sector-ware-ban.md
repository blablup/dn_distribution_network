# Sector Ware Ban — Implementation Plan

> **⚠ PIVOT (2026-07-08):** Task 2 (MD `DN_Compute_Banned_Wares` iterating `$dn_network_trade`)
> was implemented then **reverted** (wrong ware scope → always 0). The detection now lives natively
> in `ui/dn_sync.lua syncDC` via `station.zoneid → zone.policefaction → IsWareIllegalTo(ware,"player",pf)`;
> MD only mirrors the flag. **Status:** Task 1 done (ea56fe3); buy/storage suppression done (4054811,
> awaits in-game V2). Remaining: MD dispatch guards — `DN_Do_Sell` (surplus trader) and `DN_Do_Collect`
> (collector target) via inline `@$w.illegalto.{$dc.zone.policefaction}.{faction.player}`; then
> docs/version/changelog. Authoritative current design: memory `dn-sector-ware-ban` + the spec's pivot banner.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A global, opt-in option that makes a DC (and its own collectors/surplus-traders) ignore wares that are illegal in the DC's sector, while leaving existing stock drainable by other DCs where the ware is legal.

**Architecture:** Detection uses the engine-native `ware.illegalto.{DC.zone.policefaction}.{player}` (vanilla `trade.find.commander.xml:535`). Suppression happens at three layers that DN already separates: container **buy limit / storage** (Lua `syncDC`), **surplus-trader dispatch** (`DN_Do_Sell`), and **collector delivery scoring** (`DN_Do_Collect`). The DC's **sell offer is left open** so other DCs' collectors can drain existing banned stock (DN moves cargo via `create_trade_order` against player-whitelisted offers).

**Tech Stack:** X4 Mission Director XML (`md/`), Lua + FFI (`ui/dn_sync.lua`), Simple_Menu_API (options), Interact/kuertee APIs. Static gates: `xmllint`, `x4validate`. Behavioural gates: in-game + `/x4-debug`.

## Global Constraints

- **Full design authority:** `docs/superpowers/specs/2026-07-06-sector-ware-ban-design.md`. Read it first.
- **Default OFF.** `global.$dn_respect_sector_bans` defaults `0`; feature is a no-op unless the player enables it.
- **Detection is licence-aware:** `W.illegalto.{DC.zone.policefaction}.{player}`. `policefaction == null` ⇒ nothing banned.
- **Scope = DCs only** and only wares in `global.$dn_network_trade` (DN-configured wares). Non-DC stations untouched.
- **Never force the DC's sell limit to 0 for a banned ware** — that would block the wanted network drain. Suppress the DC's *own* traders at dispatch, not the offer.
- **Every code change:** `xmllint --noout` on touched XML, then `cd tools/x4validate && uv run x4validate <mod>` must print `OK: no issues found`, then rsync-deploy to `$X4_EXTENSIONS/dn_distribution_network/` (excludes `.git docs dist .claude *.md reference_code`), then in-game verify + `/x4-debug`.
- **No push until the user validates in-game** ("Ich pushe nur von mir in Game validierte states"). Commit locally; the user pushes.
- **Commit trailers:** end messages with `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01YCXmupeqKQaAwr7aaSn11Q`.
- **DN log tag:** MD `<debug_text filter="error"/>` lines prefixed `[DN]`; gate verbose lines behind `$dnl ge 2`.
- **Version bump at the end:** `content.xml` version `131` → `132`, header + `Stand 1.3.0` block, `CHANGELOG.md` `[1.3.0]`.

**Deploy command (used at the end of every task):**
```bash
rsync -a --delete \
  --exclude='.git' --exclude='docs' --exclude='dist' --exclude='.claude' \
  --exclude='*.md' --exclude='reference_code' \
  "/home/jesai/X4/x4/My Extension Work/My MODS/dn_distribution_network/" \
  "/home/jesai/X4/x4/extensions/dn_distribution_network/"
```

**x4validate command (used at the end of every task):**
```bash
cd "/home/jesai/X4/x4/My Extension Work/tools/x4validate" \
  && uv run x4validate "/home/jesai/X4/x4/My Extension Work/My MODS/dn_distribution_network"
# expect: OK: no issues found
```

---

### Task 1: Global option (var + persistence + toggle + menu + strings)

Delivers the switch with nothing wired to it yet — verifiable on its own (toggle shows, persists, logs).

**Files:**
- Modify: `md/dn_core.xml` — default in `DN_Init` (near `:113`), load in init/load path (near `:209`), new `DN_Toggle_Sector_Bans` cue (model on `DN_Toggle_Local_Prices`), write in `DN_Save_State`.
- Modify: `md/dn_menu.xml` — options-menu checkbox row (Simple_Menu_API `Register_Options_Menu` page; model on the other global-option checkboxes, e.g. the `DN_Toggle_AutoConfig`/`DN_Toggle_Local_Prices` rows).
- Modify: `t/0001.xml`, `t/0001-l044.xml` (EN), `t/0001-l049.xml` (DE) — page 55701, ids 134 (label) + 135 (mouseover).

**Interfaces:**
- Produces: `global.$dn_respect_sector_bans` (0/1), `player.entity.$dn_saved_respect_sector_bans`, cue `md.dn_core.DN_Toggle_Sector_Bans` (no param; flips + saves + forces resync).

- [ ] **Step 1: Default the var in `DN_Init`.** After the `global.$dn_tag_ships` default (`md/dn_core.xml:113`):
```xml
<set_value name="global.$dn_respect_sector_bans" exact="0"/>
```

- [ ] **Step 2: Load persisted value in the init/load path.** Alongside the `$dn_saved_tag_ships` load (`md/dn_core.xml:209`):
```xml
<do_if value="player.entity.$dn_saved_respect_sector_bans?">
  <set_value name="global.$dn_respect_sector_bans" exact="player.entity.$dn_saved_respect_sector_bans"/>
</do_if>
```

- [ ] **Step 3: Add the toggle cue** (model on `DN_Toggle_Local_Prices`). It flips the var, persists, and forces a resync so overrides recompute:
```xml
<cue name="DN_Toggle_Sector_Bans" instantiate="true">
  <conditions><event_cue_signalled/></conditions>
  <actions>
    <set_value name="$dnl" exact="if global.$dn_debug_level? then global.$dn_debug_level else 2"/>
    <set_value name="global.$dn_respect_sector_bans"
               exact="if global.$dn_respect_sector_bans? and global.$dn_respect_sector_bans == 1 then 0 else 1"/>
    <set_value name="player.entity.$dn_saved_respect_sector_bans" exact="global.$dn_respect_sector_bans"/>
    <do_if value="$dnl ge 1"><debug_text
      text="'[DN][INF][ban] Sektor-Warenverbote: ' + (if global.$dn_respect_sector_bans == 1 then 'AN' else 'AUS')"
      filter="error"/></do_if>
    <signal_cue_instantly cue="DN_Force_Resync"/>   <!-- use the mod's existing force-resync cue name -->
  </actions>
</cue>
```
  *Before writing, grep for the actual force-resync cue the other global toggles call (e.g. `DN_Toggle_Local_Prices` end) and reuse that exact cue name; do not invent one.*

- [ ] **Step 4: Persist in `DN_Save_State`.** Where the other `$dn_saved_*` scalars are written, add:
```xml
<set_value name="player.entity.$dn_saved_respect_sector_bans"
           exact="if global.$dn_respect_sector_bans? then global.$dn_respect_sector_bans else 0"/>
```

- [ ] **Step 5: Add the options-menu checkbox** in `md/dn_menu.xml`, copying an existing global-option checkbox row verbatim and changing: the bound value to `global.$dn_respect_sector_bans`, the on-click to `signal_cue_instantly cue="md.dn_core.DN_Toggle_Sector_Bans"`, and the text ids to `{55701,134}` / mouseover `{55701,135}`.

- [ ] **Step 6: Add the t-strings.** In `t/0001.xml` and `t/0001-l044.xml` (EN), page 55701, after id 133:
```xml
<t id="134">DN: Respect sector ware bans</t>
<t id="135">When enabled, distribution centers ignore wares that are illegal in their sector: no buy offer, no reserved storage (existing stock is kept), and their own collectors/surplus-traders won't handle them. Other centers may still drain existing stock to where the ware is legal. Off by default.</t>
```
  In `t/0001-l049.xml` (DE), after id 133:
```xml
<t id="134">DN: Sektor-Warenverbote beachten</t>
<t id="135">Wenn aktiv, ignorieren Distributionszentren in ihrem Sektor verbotene Waren: kein Kaufangebot, kein reservierter Lagerplatz (vorhandener Bestand bleibt), und ihre eigenen Sammler/Überschuss-Händler fassen sie nicht an. Andere Zentren dürfen vorhandenen Bestand dorthin abziehen, wo die Ware legal ist. Standard: aus.</t>
```

- [ ] **Step 7: Static gates.** `xmllint --noout md/dn_core.xml md/dn_menu.xml t/0001.xml t/0001-l044.xml t/0001-l049.xml` then x4validate (see Global Constraints). Both clean.

- [ ] **Step 8: Deploy + in-game verify.** Deploy. In-game: DN options page shows the new checkbox; toggling logs `[DN][INF][ban] Sektor-Warenverbote: AN/AUS`; save + reload keeps the state. `/x4-debug` confirms the log line and no `[=ERROR=]`.

- [ ] **Step 9: Commit.**
```bash
git add -A && git commit -m "feat(options): sector-ware-ban global toggle (no-op wiring)" # + trailers
```

---

### Task 2: Banned-set detector (MD) cached by police faction

Delivers a per-DC banned-ware set, logged, still not affecting economy — verifiable via the log (V1).

**Files:**
- Modify: `md/dn_core.xml` — new library cue `DN_Compute_Banned_Wares` (or an inline sub in the sync-prep phase) that, when `global.$dn_respect_sector_bans == 1`, builds `global.$dn_banned_by_dc = table[ dcRef → table["$"+wareid → true] ]`, cached by police faction, and a debug dump.

**Interfaces:**
- Consumes: `global.$dn_network_trade` (configured ware keys), `global.$dn_dc_list`.
- Produces: `global.$dn_banned_by_dc.{dc}` = `table["$"+wareid → true]` (empty table if nothing banned or feature OFF). Read by Tasks 3–5. Helper predicate (inline): `W.illegalto.{$dc.zone.policefaction}.{player}`.

- [ ] **Step 1: Write the compute cue.** Iterate DCs; for each, resolve `$pf = $dc.zone.policefaction`; if `$pf` null → empty set. Cache per `$pf` so DCs sharing a jurisdiction reuse the set. For each configured ware key W in `global.$dn_network_trade`, test the ban:
```xml
<cue name="DN_Compute_Banned_Wares" instantiate="true">
  <conditions><event_cue_signalled/></conditions>
  <actions>
    <set_value name="$dnl" exact="if global.$dn_debug_level? then global.$dn_debug_level else 2"/>
    <set_value name="global.$dn_banned_by_dc" exact="table[]"/>
    <do_if value="global.$dn_respect_sector_bans? and global.$dn_respect_sector_bans == 1
                  and global.$dn_dc_list? and global.$dn_network_trade?">
      <set_value name="$pf_cache" exact="table[]"/>   <!-- policefaction ref → banned set -->
      <do_all exact="global.$dn_dc_list.count" counter="$bi">
        <set_value name="$bdc" exact="global.$dn_dc_list.{$bi}"/>
        <do_if value="not $bdc.exists"><continue/></do_if>
        <set_value name="$pf" exact="@$bdc.zone.policefaction"/>
        <do_if value="not $pf?">
          <!-- unowned/contested: nothing banned -->
          <set_value name="global.$dn_banned_by_dc.{$bdc}" exact="table[]"/>
          <continue/>
        </do_if>
        <do_if value="$pf_cache.{$pf}?">
          <set_value name="global.$dn_banned_by_dc.{$bdc}" exact="$pf_cache.{$pf}"/>
          <continue/>
        </do_if>
        <!-- compute for this jurisdiction -->
        <set_value name="$banned" exact="table[]"/>
        <do_for_each name="$w" valuename="$wcfg" in="global.$dn_network_trade">
          <!-- $w is the ware ref key of the NetTrade table -->
          <do_if value="$w.illegalto.{$pf}.{player}">
            <set_value name="$banned.{$w}" exact="true"/>
          </do_if>
        </do_for_each>
        <set_value name="$pf_cache.{$pf}" exact="$banned"/>
        <set_value name="global.$dn_banned_by_dc.{$bdc}" exact="$banned"/>
        <do_if value="$dnl ge 2"><debug_text
          text="'[DN][INF][ban] ' + $bdc.idcode + ' (' + $pf.name + '): ' + $banned.keys.count + ' verbotene Ware(n)'"
          filter="error"/></do_if>
      </do_all>
    </do_if>
  </actions>
</cue>
```
  *Note:* confirm the iteration idiom over `global.$dn_network_trade` matches how DN already loops it elsewhere (it keys by ware ref — see the `$dn_network_trade.{$ware}` reads at `md/dn_core.xml:1027,1037,1145`). If the keys are ware refs, `$w.illegalto…` works directly; if they are `"$"+id` strings, resolve the ware first the same way the existing loops do.

- [ ] **Step 2: Signal the compute cue at the start of the sync prep**, before per-DC sync runs (so Task 3 can read the set). Grep for where `DN_Do_Sync` / the sync loop begins and `signal_cue_instantly cue="DN_Compute_Banned_Wares"` there.

- [ ] **Step 3: Static gates.** `xmllint` + x4validate clean.

- [ ] **Step 4: Deploy + verify V1.** Enable the option. Ensure a DC exists in *Zweiter Kontakt II Unruheherd* (or any sector where a NetTrade-configured ware is illegal). `/x4-debug`: expect `[DN][INF][ban] <DC> (<faction>): N verbotene Ware(n)` with N ≥ 1 and the ware being the expected one (e.g. spacefuel). A DC in a legal sector logs `0`.

- [ ] **Step 5: Commit.**
```bash
git add -A && git commit -m "feat(ban): compute banned-ware set per DC (cached by police faction)" # + trailers
```

---

### Task 3: Suppress buy offer + storage reservation (Lua `syncDC`)

**Files:**
- Modify: `ui/dn_sync.lua` — `syncDC(...)` gains a `bannedWares` param (parallel to `lockedWares`); banned ware ⇒ buy limit 0 + skip storage override unless current stock > 0.
- Modify: `md/dn_core.xml` — the MD site that calls the Lua sync per DC passes `global.$dn_banned_by_dc.{dc}` as the new arg (same marshalling as `lockedWares`).

**Interfaces:**
- Consumes: `global.$dn_banned_by_dc.{dc}` (Task 2), the existing `isWareLocked`/`lockedWares` marshalling (`ui/dn_sync.lua:260-268`).
- Produces: banned wares have buy limit 0 and no new storage reserve at their DC. Sell path untouched.

- [ ] **Step 1: Add a `bannedWares` predicate**, mirroring `isWareLocked` (`ui/dn_sync.lua:260`):
```lua
local function isWareBanned(bannedWares, ware)
    if type(bannedWares) ~= "table" then return false end
    local v = bannedWares[ware]
    if v == nil then v = bannedWares["$" .. ware] end
    return v == true
end
```

- [ ] **Step 2: Thread the param.** Add `bannedWares` to the `syncDC(...)` signature (after `lockedWares`) and to the MD call site's argument list. In the per-ware loop of `syncDC`, at the point where the **buy limit override** is decided (`ui/dn_sync.lua:~306-376`), short-circuit banned wares:
```lua
local banned = isWareBanned(bannedWares, ware)
if banned then
    -- no buy offer for a sector-banned ware
    C.SetContainerBuyLimitOverride(tgtID64, ware, 0)
    -- reserve storage only if stock already present; else leave no override
    local have = 0
    do
        local cap = tgtData and tgtData[ware]
        have = (cap and cap.count) or 0   -- use the stock field already collected for this ware
    end
    if have <= 0 then
        C.ClearContainerBuyLimitOverride(tgtID64, ware) -- ensure no reserve is left standing
        C.SetContainerBuyLimitOverride(tgtID64, ware, 0)
    end
    -- IMPORTANT: do NOT touch the sell override here (existing stock must stay drainable)
    goto continue_ware   -- or restructure to skip the normal buy/storage block
end
```
  *Adapt the stock lookup to the actual field `collectWareData` stores (`ui/dn_sync.lua:133-208` — use the same `count`/`storageLimit` fields the function already reads). Keep the sell branch (`~395-430`) running normally.*

- [ ] **Step 3: Static gate (Lua).** `luacheck ui/dn_sync.lua` if available, else `xmllint` is N/A for Lua — at minimum load-test in-game. Run x4validate (validates the mod tree; Lua is loaded by the game).

- [ ] **Step 4: Deploy + verify V2.** With a DC holding **zero** of the banned ware: after a sync, the DC shows **no buy offer** for it and **no reserved storage**. With a DC that **already holds** some: the existing stock and its storage remain. `/x4-debug` for `[DN]` sync lines; no Lua errors.

- [ ] **Step 5: Commit.**
```bash
git add -A && git commit -m "feat(ban): DC makes no buy offer / no new storage reserve for banned wares" # + trailers
```

---

### Task 4: Own surplus-traders skip banned wares (`DN_Do_Sell`)

**Files:**
- Modify: `md/dn_core.xml` — in `DN_Do_Sell` (cue at `:2356`), where a surplus-trader's ware to sell is chosen (the `$ntw` per-ware loop, `~2538-2730`), skip a ware banned at that trader's home DC.

**Interfaces:**
- Consumes: `global.$dn_banned_by_dc.{dc}` (Task 2); the loop's current DC (`$dc`) and ware (`$ntw`).
- Produces: no surplus-trader hauls a ware banned at its home DC.

- [ ] **Step 1: Add the guard** at the top of the per-ware body in `DN_Do_Sell`, right after the ware `$ntw` is established for the home DC `$dc`:
```xml
<do_if value="global.$dn_respect_sector_bans? and global.$dn_respect_sector_bans == 1
              and global.$dn_banned_by_dc.{$dc}? and (global.$dn_banned_by_dc.{$dc}.{$ntw}?
              or @global.$dn_banned_by_dc.{$dc}.{$ntw})">
  <do_if value="$dnl ge 3"><debug_text
    text="'[DN][INF][ban][sell] ' + $dc.idcode + ' überspringt verbotene Ware ' + $ntw.name" filter="error"/></do_if>
  <continue/>
</do_if>
```
  *Confirm the exact loop variable for the home DC and the ware at that point (grep `DN_Do_Sell` for the `$ntw`/DC vars). The key is: the ship being dispatched belongs to DC `$dc`; skip `$ntw` if banned at `$dc`.*

- [ ] **Step 2: Static gates.** `xmllint` + x4validate clean.

- [ ] **Step 3: Deploy + verify V3 (traders).** A surplus-trader homed at the banning DC no longer loads/sells the banned ware to NPCs (watch for the absence of `[DN][INF][sell]` trade lines for that ware at that DC; enable `$dn_debug_level ge 3` to see the skip line). Other DCs' traders unaffected.

- [ ] **Step 4: Commit.**
```bash
git add -A && git commit -m "feat(ban): surplus-traders skip wares banned at their home DC" # + trailers
```

---

### Task 5: Collectors don't deliver banned wares into a banning DC (`DN_Do_Collect`)

Enables the wanted drain: banned DC is never a **target** for the ware, so only *legal* DCs pull it — draining the banned DC.

**Files:**
- Modify: `md/dn_core.xml` — in the collect scoring (`DN_Do_Collect`, cue at `:3473`; ware/target scoring in the `~3620-3460` disposition body), skip scoring a ware as a **delivery to a target DC** when it is banned at that target DC.

**Interfaces:**
- Consumes: `global.$dn_banned_by_dc.{dc}` (Task 2); the scoring loop's candidate target DC and ware refs.
- Produces: banned ware never delivered into a banning DC; collectors homed at a banning DC never load it; collectors homed at a *legal* DC still may (drain).

- [ ] **Step 1: Add the target guard** where the scoring evaluates "deliver ware W to target DC T" (the candidate-target loop). Immediately after W and T are known for a candidate move:
```xml
<do_if value="global.$dn_respect_sector_bans? and global.$dn_respect_sector_bans == 1
              and $T.isclass.station and global.$dn_banned_by_dc.{$T}?
              and (global.$dn_banned_by_dc.{$T}.{$W}? or @global.$dn_banned_by_dc.{$T}.{$W})">
  <do_if value="$dnl ge 3"><debug_text
    text="'[DN][INF][ban][collect] Ziel ' + $T.idcode + ' verbotene Ware ' + $W.name + ' → nicht liefern' filter='error'"/></do_if>
  <continue/>   <!-- skip this (ware,target) candidate; other targets/wares still score -->
</do_if>
```
  *Use the plan's actual target-DC and ware variable names from the scoring loop (grep `DN_Do_Collect` for the candidate-target/ware locals). Only guard **DC-station** targets (`$T.isclass.station` and `global.$dn_banned_by_dc.{$T}?`); factories/build storage are out of scope and simply won't be in `$dn_banned_by_dc`.*

- [ ] **Step 2: Static gates.** `xmllint` + x4validate clean.

- [ ] **Step 3: Deploy + verify V3 (collectors) + V4 (drain).**
  - V3: the banning DC's own collectors no longer bring the banned ware in.
  - V4: seed the banning DC with existing banned stock; a DC in a **legal** sector with demand pulls that stock out over time (watch `[DN][INF][collect]` trade lines moving the ware from the banning DC to the legal DC). Drain stops when the legal DC is full / source empty.

- [ ] **Step 4: Commit.**
```bash
git add -A && git commit -m "feat(ban): don't deliver banned wares into a banning DC (enables legal-DC drain)" # + trailers
```

---

### Task 6: Docs, version bump, changelog, final validation

**Files:**
- Modify: `content.xml` — `version="131"`→`"132"`; header comment; `Stand 1.3.0 (v132)` block.
- Modify: `CHANGELOG.md` — `## [1.3.0] — <date>` with an `### Added` entry.
- Modify: `docs/` — add a short user-facing note (e.g. in `docs/configuration.md` / options section) describing the toggle and the drain behaviour. Update `KNOWLEDGEBASE.md` with the illegality idiom (`ware.illegalto.{zone.policefaction}.{player}`) and the trade-offer/closed-rule linchpin.

- [ ] **Step 1: Bump `content.xml`** version + header + `Stand 1.3.0 (v132)` block summarising the feature, the default-off, and the drain nuance.

- [ ] **Step 2: Add `CHANGELOG.md` `[1.3.0]`** `### Added` entry.

- [ ] **Step 3: User docs + KB note** (the illegality idiom + why the sell offer stays open).

- [ ] **Step 4: Full static gate.** `xmllint --noout content.xml` + x4validate `OK: no issues found`.

- [ ] **Step 5: Deploy + full regression pass** (V1–V7 from the spec, plus a normal DN loop with the option **OFF** to confirm zero behavioural change). `/x4-debug` clean.

- [ ] **Step 6: Commit.**
```bash
git add -A && git commit -m "docs+meta: sector ware ban feature (v132 / 1.3.0)" # + trailers
```

---

## Self-Review

**Spec coverage:** §2 detection → Task 2. §4.1 buy/§4.2 storage → Task 3. §4.4 traders → Task 4. §4.5 collectors + §1 drain → Task 5. §5 option/persistence → Task 1. §6 MD→Lua plumbing → Tasks 2+3. §8 V1–V7 → verification steps across Tasks 2–6. Non-goals (§7): no task touches non-DC stations or NPC/police logic — respected.

**Placeholder scan:** MD/Lua snippets are concrete but flagged where the implementer must confirm exact loop-variable names in `DN_Do_Sell` / `DN_Do_Collect` / the `dn_sync` stock field — these are read-and-match steps, not invention. This is inherent to editing large existing MD loops; each is paired with a grep instruction and an in-game verification, not left as "handle it."

**Type consistency:** `global.$dn_respect_sector_bans` (0/1), `player.entity.$dn_saved_respect_sector_bans`, `global.$dn_banned_by_dc.{dc}` = `table["$"+wareid→true]`, `DN_Toggle_Sector_Bans`, `DN_Compute_Banned_Wares`, Lua `isWareBanned(bannedWares, ware)` / `syncDC(..., lockedWares, bannedWares, ...)` — names used identically across Tasks 1–5.

## Key risks

1. **`global.$dn_network_trade` key form** (ware refs vs `"$"+id` strings) determines whether `$w.illegalto…` works directly. Task 2 Step 1 flags it; resolve by matching the existing loops at `md/dn_core.xml:1027/1037/1145`. **Verify before writing Task 2.**
2. **Draining depends on the sell offer staying open.** If any task accidentally forces the banned DC's sell limit to 0, V4 fails. Task 3 Step 2 explicitly forbids touching the sell branch.
3. **`zone.policefaction` vs `sector.policefaction`.** Vanilla uses zone; a DC's `.zone` should resolve. If a DC returns null zone in some state, fall back to `$dc.sector.policefaction`. Confirm in V1.
4. **All behavioural claims are in-game-only.** x4validate/xmllint are necessary, not sufficient — every task ends with a real in-game check + `/x4-debug`.
