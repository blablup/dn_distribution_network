# Network-wide Best-Price Selling — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sell network surplus at the best price-after-distance, routing goods to the best-selling DC via the existing collect loop, with the heavy NPC scan cached once per sync cycle.

**Architecture:** Sync loop builds a per-DC best-buyer cache (`$dn_sell_best`) and derives price-driven `$dn_sell_pull` targets using a per-inter-DC-hop price discount. The collect loop honours `$dn_sell_pull` by raising the target DC's effective fill (capped by buyer amount, ranked below consumption demand). The sell loop selects the buyer from the cache and re-validates the live offer at execution.

**Tech Stack:** X4 Mission Director XML (`md/dn_core.xml`). No unit-test harness — verification is `xmllint` (well-formedness) plus in-game `debuglog.log` inspection. Commit after each task.

**Verification log path:** `/home/jesai/X4/x4/Egosoft/X4/35279408/debuglog.log`

---

### Task 1: Config — per-hop relay discount

**Files:**
- Modify: `md/dn_core.xml` (config block, after `global.$dn_collect_min_fill_score`, ~line 84)

- [ ] **Step 1: Add the setting**

Insert after the `$dn_collect_min_fill_score` line:

```xml
<!-- Verkaufs-Relay: Preis-Abschlag pro Inter-DC-Sprung beim Vergleich, ob ein
     weiter entfernter DC trotz Transportweg den besseren Verkaufspreis bietet.
     effPreis_B = preis_B * (1 - discount)^Spruenge(A->B). Ein entfernterer DC
     gewinnt nur, wenn sein abgezinster Preis den lokalen schlaegt. Lokale
     DC->NPC-Spruenge zaehlen NICHT. Default 0.10 = 10% pro Sprung. -->
<set_value name="global.$dn_sell_relay_discount" exact="0.10f"/>
```

- [ ] **Step 2: Validate**

Run: `xmllint --noout md/dn_core.xml && echo OK`
Expected: `OK`

- [ ] **Step 3: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(sell): add configurable per-hop relay discount setting"
```

---

### Task 2: Sync loop — build `$dn_sell_best` cache

**Files:**
- Modify: `md/dn_core.xml` — insert a new phase in `DN_Do_Sync` actions **after the FESTPREISE phase and before the DEMAND-PHASE** (immediately before line `<!-- ... DEMAND-PHASE ...`, ~line 964).

**Data shape:** `global.$dn_sell_best.{dc}.{ware} = table[$price=, $amount=, $npc=]` — best NPC buyer reachable in that DC's manager range, per sellable NetTrade ware. Also `global.$dn_sell_net.{ware} = table[$c=, $t=]` aggregate (count/target) reused in Task 3.

- [ ] **Step 1: Insert the cache-build phase**

```xml
<!-- ══════════════════════════════════════════════════════════════
     VERKAUFS-CACHE: pro DC den besten erreichbaren NPC-Kaeufer je
     verkaufbarer NetTrade-Ware (Preis + Menge + Station) ermitteln.
     Laeuft inline einmal pro Sync (~300s), wie die FESTPREISE-Phase.
     Begrenzt auf Waren mit sell_pct>0 → wenige Lookups.
══════════════════════════════════════════════════════════════════ -->
<set_value name="global.$dn_sell_best" exact="table[]"/>
<set_value name="global.$dn_sell_net"  exact="table[]"/>
<do_if value="global.$dn_network_trade? and @global.$dn_network_trade.keys.count and $dc_list.count gt 0">
  <set_value name="$sb_keys" exact="global.$dn_network_trade.keys.list"/>
  <!-- Verkaufbare Waren vorab herausfiltern -->
  <set_value name="$sb_wares" exact="[]"/>
  <do_all exact="$sb_keys.count" counter="$sbk">
    <set_value name="$sbw" exact="$sb_keys.{$sbk}"/>
    <do_if value="global.$dn_network_trade.{$sbw}? and @global.$dn_network_trade.{$sbw}.$sell_pct
                  and global.$dn_network_trade.{$sbw}.$sell_pct gt 0.0f">
      <append_to_list name="$sb_wares" exact="$sbw"/>
    </do_if>
  </do_all>

  <!-- Aggregierten Netz-Fuellstand je verkaufbarer Ware (fuer Task 3) -->
  <do_all exact="$sb_wares.count" counter="$sbwi">
    <set_value name="$sbware" exact="$sb_wares.{$sbwi}"/>
    <set_value name="$sb_netc" exact="0"/>
    <set_value name="$sb_nett" exact="0"/>
    <do_all exact="$dc_list.count" counter="$sbni">
      <set_value name="$sbndc" exact="$dc_list.{$sbni}"/>
      <do_if value="not $sbndc.exists"><continue/></do_if>
      <set_value name="$sbnc" exact="@$sbndc.cargo.{$sbware}.count"/>
      <do_if value="not $sbnc?"><set_value name="$sbnc" exact="0"/></do_if>
      <set_value name="$sbnt" exact="@$sbndc.cargo.{$sbware}.target"/>
      <do_if value="not $sbnt?"><set_value name="$sbnt" exact="0"/></do_if>
      <set_value name="$sb_netc" exact="$sb_netc + $sbnc"/>
      <set_value name="$sb_nett" exact="$sb_nett + $sbnt"/>
    </do_all>
    <set_value name="global.$dn_sell_net.{$sbware}" exact="table[$c=$sb_netc, $t=$sb_nett]"/>
  </do_all>

  <!-- Pro DC: erreichbare NPC-Stationen, bester Kaeufer je Ware -->
  <find_station name="$sb_all_st" space="player.galaxy" multiple="true"/>
  <do_all exact="$dc_list.count" counter="$sbdci">
    <set_value name="$sbdc" exact="$dc_list.{$sbdci}"/>
    <do_if value="not $sbdc.exists"><continue/></do_if>
    <set_value name="global.$dn_sell_best.{$sbdc}" exact="table[]"/>

    <set_value name="$sb_mgr" exact="0"/>
    <do_if value="@$sbdc.tradenpc.skill.management">
      <set_value name="$sb_mgr" exact="$sbdc.tradenpc.skill.management"/>
    </do_if>
    <set_value name="$sb_max" exact="[1, $sb_mgr / 3].max"/>

    <!-- NPCs in eigener Reichweite -->
    <set_value name="$sb_npc" exact="[]"/>
    <do_all exact="$sb_all_st.count" counter="$sbai">
      <set_value name="$sbst" exact="$sb_all_st.{$sbai}"/>
      <do_if value="not $sbst.exists or $sbst.isplayerowned"><continue/></do_if>
      <set_value name="$sbd" exact="@$sbdc.sector.gatedistance.{$sbst.sector}"/>
      <do_if value="not $sbd?"><set_value name="$sbd" exact="0"/></do_if>
      <do_if value="$sbd le $sb_max"><append_to_list name="$sb_npc" exact="$sbst"/></do_if>
    </do_all>

    <do_all exact="$sb_wares.count" counter="$sbwj">
      <set_value name="$sbw2" exact="$sb_wares.{$sbwj}"/>
      <set_value name="$sb_bp" exact="null"/>
      <set_value name="$sb_ba" exact="0"/>
      <set_value name="$sb_bn" exact="null"/>
      <do_all exact="$sb_npc.count" counter="$sbnj">
        <set_value name="$sbnpc" exact="$sb_npc.{$sbnj}"/>
        <do_if value="not $sbnpc.exists"><continue/></do_if>
        <find_buy_offer buyer="$sbnpc" wares="$sbw2" result="$sb_bo"/>
        <do_if value="$sb_bo == null or not @$sb_bo.price"><continue/></do_if>
        <do_if value="$sb_bp == null or @$sb_bo.price gt $sb_bp">
          <set_value name="$sb_bp" exact="@$sb_bo.price"/>
          <set_value name="$sb_ba" exact="if @$sb_bo.amount then $sb_bo.amount else 0"/>
          <set_value name="$sb_bn" exact="$sbnpc"/>
        </do_if>
      </do_all>
      <do_if value="$sb_bp != null and $sb_bn != null">
        <set_value name="global.$dn_sell_best.{$sbdc}.{$sbw2}"
                   exact="table[$price=$sb_bp, $amount=$sb_ba, $npc=$sb_bn]"/>
      </do_if>
    </do_all>
  </do_all>
  <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sellcache] best-buyer Cache gebaut: ' + $sb_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
</do_if>
```

- [ ] **Step 2: Validate**

Run: `xmllint --noout md/dn_core.xml && echo OK`
Expected: `OK`

- [ ] **Step 3: In-game check (note for tester)**

Expected log line each sync: `[DN][INF][sellcache] best-buyer Cache gebaut: N Waren x M DCs`.

- [ ] **Step 4: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(sell): build per-DC best-buyer cache in sync loop"
```

---

### Task 3: Sync loop — derive `$dn_sell_pull` (relay decision)

**Files:**
- Modify: `md/dn_core.xml` — append directly after the Task 2 block (still before DEMAND-PHASE).

**Data shape:** `global.$dn_sell_pull.{dc}.{ware} = table[$urg=, $amt=]` — urgency `0..0.49`, amount capped by buyer appetite minus current stock.

- [ ] **Step 1: Insert the relay-decision block**

```xml
<!-- ══════════════════════════════════════════════════════════════
     SELL-PULL: fuer jede verkaufbare Ware ueber dem sell_pct-Aggregat
     pruefen, ob der Ueberschuss eines DCs anderswo (nach Sprung-Abschlag)
     besser verkauft wird. Falls ja → Pull am Ziel-DC registrieren.
══════════════════════════════════════════════════════════════════ -->
<set_value name="global.$dn_sell_pull" exact="table[]"/>
<do_if value="global.$dn_sell_best? and $dc_list.count gt 1 and global.$dn_network_trade?">
  <set_value name="$sp_disc" exact="if global.$dn_sell_relay_discount? then global.$dn_sell_relay_discount else 0.10f"/>
  <set_value name="$sp_keys" exact="global.$dn_network_trade.keys.list"/>
  <do_all exact="$sp_keys.count" counter="$spk">
    <set_value name="$spw" exact="$sp_keys.{$spk}"/>
    <do_if value="not global.$dn_network_trade.{$spw}? or not @global.$dn_network_trade.{$spw}.$sell_pct
                  or global.$dn_network_trade.{$spw}.$sell_pct le 0.0f"><continue/></do_if>
    <!-- Aggregat-Gate: nur echter Netz-Ueberschuss -->
    <set_value name="$sp_pct" exact="global.$dn_network_trade.{$spw}.$sell_pct"/>
    <do_if value="not global.$dn_sell_net.{$spw}?"><continue/></do_if>
    <set_value name="$sp_nt" exact="global.$dn_sell_net.{$spw}.$t"/>
    <set_value name="$sp_nc" exact="global.$dn_sell_net.{$spw}.$c"/>
    <do_if value="$sp_nt le 0 or ($sp_nc * 1.0f / $sp_nt) lt $sp_pct"><continue/></do_if>

    <!-- geordnete Paare (A=Quelle mit Ueberschuss, B=besseres Ziel) -->
    <do_all exact="$dc_list.count" counter="$spai">
      <set_value name="$spA" exact="$dc_list.{$spai}"/>
      <do_if value="not $spA.exists or not global.$dn_sell_best.{$spA}? or not global.$dn_sell_best.{$spA}.{$spw}?"><continue/></do_if>
      <!-- A muss Ueberschuss haben (Bestand vorhanden) -->
      <set_value name="$spA_cnt" exact="@$spA.cargo.{$spw}.count"/>
      <do_if value="not $spA_cnt? or $spA_cnt le 0"><continue/></do_if>
      <set_value name="$spA_loc" exact="global.$dn_sell_best.{$spA}.{$spw}.$price"/>

      <do_all exact="$dc_list.count" counter="$spbi">
        <set_value name="$spB" exact="$dc_list.{$spbi}"/>
        <do_if value="$spB == $spA or not $spB.exists or not global.$dn_sell_best.{$spB}? or not global.$dn_sell_best.{$spB}.{$spw}?"><continue/></do_if>
        <set_value name="$spB_price" exact="global.$dn_sell_best.{$spB}.{$spw}.$price"/>
        <do_if value="$spB_price le $spA_loc"><continue/></do_if>
        <!-- Sprung-Abschlag A->B -->
        <set_value name="$sp_hops" exact="@$spA.sector.gatedistance.{$spB.sector}"/>
        <do_if value="not $sp_hops?"><set_value name="$sp_hops" exact="0"/></do_if>
        <set_value name="$sp_eff" exact="$spB_price * 1.0f"/>
        <do_all exact="$sp_hops" counter="$sph">
          <set_value name="$sp_eff" exact="$sp_eff * (1.0f - $sp_disc)"/>
        </do_all>
        <do_if value="$sp_eff le $spA_loc"><continue/></do_if>

        <!-- Pull am Ziel B: Menge = Kaeufer-Appetit - B-Bestand, Urgency aus Preisvorteil -->
        <set_value name="$spB_amt" exact="global.$dn_sell_best.{$spB}.{$spw}.$amount"/>
        <set_value name="$spB_cnt" exact="@$spB.cargo.{$spw}.count"/>
        <do_if value="not $spB_cnt?"><set_value name="$spB_cnt" exact="0"/></do_if>
        <set_value name="$sp_amt" exact="[$spB_amt - $spB_cnt, 0].max"/>
        <do_if value="$sp_amt le 0"><continue/></do_if>
        <set_value name="$sp_urg" exact="[($sp_eff - $spA_loc) / $spA_loc, 0.49f].min"/>

        <do_if value="not global.$dn_sell_pull.{$spB}?">
          <set_value name="global.$dn_sell_pull.{$spB}" exact="table[]"/>
        </do_if>
        <do_if value="not global.$dn_sell_pull.{$spB}.{$spw}? or global.$dn_sell_pull.{$spB}.{$spw}.$urg lt $sp_urg">
          <set_value name="global.$dn_sell_pull.{$spB}.{$spw}" exact="table[$urg=$sp_urg, $amt=$sp_amt]"/>
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sellpull] ' + $spw.id + ': ' + $spA.name + ' (' + $spA_loc + ') -> ' + $spB.name + ' eff=' + $sp_eff + ' urg=' + $sp_urg + ' amt=' + $sp_amt" filter="error"/></do_if>
        </do_if>
      </do_all>
    </do_all>
  </do_all>
</do_if>
```

- [ ] **Step 2: Validate**

Run: `xmllint --noout md/dn_core.xml && echo OK`
Expected: `OK`

- [ ] **Step 3: In-game check (note for tester)**

Expected when a better remote market exists: `[DN][INF][sellpull] medicalsupplies: DIST A (58) -> DIST B eff=79 urg=0.36 amt=...`.

- [ ] **Step 4: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(sell): derive price-driven DC sell-pull targets"
```

---

### Task 4: Collect loop — honour `$dn_sell_pull`

**Files:**
- Modify: `md/dn_core.xml` — in `DN_Do_Collect`, the dst-evaluation block, right after `$dst_fill` and the demand reads are computed (after line ~3940, before `$dst_pulls_demand` at line 3941).

**Behaviour:** raise the destination's effective target by the pull amount (so a "full" sell-DC is still supplied) and lift its effective demand to at least the pull urgency (ranked below real consumption since urg ≤ 0.49).

- [ ] **Step 1: Insert sell-pull adjustment**

Locate (line ~3934-3941):
```xml
                        <do_if value="global.$dn_dc_demand.{$dst}? and global.$dn_dc_demand.{$dst}.{$w}?">
                          <set_value name="$dst_dc_demand" exact="global.$dn_dc_demand.{$dst}.{$w}"/>
                        </do_if>
                        <do_if value="global.$dn_dc_demand.{$src}? and global.$dn_dc_demand.{$src}.{$w}?">
                          <set_value name="$src_dc_demand" exact="global.$dn_dc_demand.{$src}.{$w}"/>
                        </do_if>
                      </do_if>
                      <set_value name="$dst_pulls_demand" exact="$dst_dc_demand gt $src_dc_demand"/>
```

Insert immediately **before** `<set_value name="$dst_pulls_demand" ...>`:
```xml
                      <!-- SELL-PULL: Ziel-DC ist profitabler Verkaufsort fuer diese Ware.
                           Effektives Ziel-Target um die Kaeufer-Menge anheben (damit ein
                           bereits "voller" DC weiter beliefert wird) und Demand mindestens
                           auf die Pull-Urgency heben (≤0.49 → Verbrauch dominiert). -->
                      <do_if value="global.$dn_sell_pull.{$dst}? and global.$dn_sell_pull.{$dst}.{$w}?">
                        <set_value name="$sp_pull_amt" exact="global.$dn_sell_pull.{$dst}.{$w}.$amt"/>
                        <do_if value="$sp_pull_amt gt 0">
                          <set_value name="$dst_target" exact="$dst_target + $sp_pull_amt"/>
                          <set_value name="$dst_fill" exact="$dst_cur_w * 1.0f / $dst_target"/>
                        </do_if>
                        <do_if value="global.$dn_sell_pull.{$dst}.{$w}.$urg gt $dst_dc_demand">
                          <set_value name="$dst_dc_demand" exact="global.$dn_sell_pull.{$dst}.{$w}.$urg"/>
                        </do_if>
                      </do_if>
```

NOTE: `$dst_target` and `$dst_fill` were set just above (lines 3907 / 3918); recomputing `$dst_fill` here keeps the later stage logic consistent. The hard gate `not $dst_cur_w?` (line 3913) is unchanged — sell-pull only works if the target DC already has the ware allocated (true for NetTrade wares via auto-config). This is an accepted edge case.

- [ ] **Step 2: Validate**

Run: `xmllint --noout md/dn_core.xml && echo OK`
Expected: `OK`

- [ ] **Step 3: In-game check (note for tester)**

Expected: collect log shows `OVERRIDE Fairness` / supply trips toward the sell-pull DC for the ware; that DC's stock rises toward the buyer amount.

- [ ] **Step 4: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(collect): route surplus toward price-driven sell-pull DCs"
```

---

### Task 5: Sell loop — select buyer from cache, re-validate at execution

**Files:**
- Modify: `md/dn_core.xml` — `DN_Do_Sell`, the NPC-buyer scan that builds `$sell_opps` (lines ~2798-2831).

**Behaviour:** instead of scanning all in-range NPCs live and scoring by volume/distance, read the single cached best buyer for this DC+ware and build one sell-opp from it. The downstream execution already calls offers per ship; we re-validate the cached NPC with `find_buy_offer tradepartner="$ship"` so a stale price/amount can never create a bad trade.

- [ ] **Step 1: Replace the live NPC scan**

Replace the block (lines ~2798-2831):
```xml
                  <!-- NPC-Käufer in Reichweite suchen -->
                  <do_all exact="$npc_in_range.count" counter="$snbi">
                    ... (entire live-scan loop building $sell_opps) ...
                  </do_all>
```

with:
```xml
                  <!-- Besten NPC-Kaeufer aus dem Sync-Cache lesen (kein Live-Scan).
                       Re-Validierung erfolgt bei der Ausfuehrung via find_buy_offer. -->
                  <do_if value="global.$dn_sell_best.{$dc}? and global.$dn_sell_best.{$dc}.{$sware}?">
                    <set_value name="$snpc" exact="global.$dn_sell_best.{$dc}.{$sware}.$npc"/>
                    <do_if value="$snpc.exists">
                      <set_value name="$npc_buy_avail" exact="global.$dn_sell_best.{$dc}.{$sware}.$amount"/>
                      <do_if value="not $npc_buy_avail? or $npc_buy_avail le 0"><set_value name="$npc_buy_avail" exact="$dc_sell_avail"/></do_if>
                      <set_value name="$sscore" exact="global.$dn_sell_best.{$dc}.{$sware}.$price * 1.0f"/>
                      <append_to_list name="$sell_opps"
                        exact="table[$ware=$sware, $src=$dc, $dst=$snpc,
                                     $src_offer=$dc_sell, $dst_offer=null,
                                     $src_avail=$dc_sell_avail, $dst_avail=$npc_buy_avail,
                                     $score=$sscore]"/>
                    </do_if>
                  </do_if>
```

NOTE: `$dst_offer` is now `null` (the cached offer ref does not survive; it is re-fetched at execution). Verify the execution block fetches a fresh buy offer for `$sopp.$dst` with `tradepartner="$ship"` before `create_trade_order`; if it currently reuses `$sopp.$dst_offer`, add a `find_buy_offer tradepartner="$ship" buyer="$sopp.$dst" wares="$sopp.$ware" result="..."` there and skip the opp if null. (Inspect lines ~2852-2960 during execution and adapt.)

- [ ] **Step 2: Validate**

Run: `xmllint --noout md/dn_core.xml && echo OK`
Expected: `OK`

- [ ] **Step 3: In-game check (note for tester)**

Expected: surplus traders sell `medicalsupplies` at ≈ the network-best price (≥ ~88 Cr), not 58 Cr; sell-loop frame cost drops (no per-cycle NPC rescan).

- [ ] **Step 4: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(sell): pick buyer from cache, re-validate live at execution"
```

---

### Task 6: Docs

**Files:**
- Modify: `CHANGELOG.md` ([Unreleased] → Added), `TODO.md` (verification item)

- [ ] **Step 1: CHANGELOG — add under `### Added`**

```markdown
- **Network-wide best-price selling.** Surplus is now sold at the best
  price-after-distance across the DC network. The sync loop caches each DC's best
  reachable NPC buyer (price + amount); a per-inter-DC-hop price discount
  (`$dn_sell_relay_discount`, default 10 %/hop) decides when moving a ware to a
  better-paying DC is worth the transport, and the existing collect loop performs
  the move (amount-capped by the buyer's appetite, ranked below consumption demand).
  Fixes surplus selling far below reachable prices (e.g. medicine at 58 Cr while
  88–89 Cr buyers were in range).
```

- [ ] **Step 2: TODO — add verification item under Open Verifications**

```markdown
- [ ] **Network best-price selling** — verify surplus sells at the network-best
  price (`$dn_sell_best` cache), that `$dn_sell_pull` routes wares to the
  best-paying DC without thrashing, transported amount ≤ buyer appetite, and that
  consumption demand still outranks sell-pull (urg ≤ 0.49). Tune
  `$dn_sell_relay_discount` if relays reach too far / too short.
```

- [ ] **Step 3: Commit**

```bash
git add CHANGELOG.md TODO.md
git commit -m "docs: changelog + verification item for best-price selling"
```

---

## Self-Review

**Spec coverage:** cache (Task 2) ✓; per-hop discount rule (Task 1+3) ✓; sell-pull via collect loop, amount-capped, sub-consumption (Task 3+4) ✓; sell-from-cache + re-validate (Task 5) ✓; local jumps don't count — only inter-DC `gatedistance` is discounted (Task 3) ✓; consumer protection via `sell_pct` aggregate gate (Task 3) ✓; docs (Task 6) ✓.

**Open risk flagged for execution:** Task 5 depends on how the existing execution block obtains the buy offer; Step 1 NOTE requires inspecting lines ~2852-2960 and adding a `find_buy_offer tradepartner="$ship"` re-validation if it currently relied on `$sopp.$dst_offer`. Resolve during execution, not as a placeholder — the concrete fallback (fetch fresh, skip if null) is specified.

**Type consistency:** `$dn_sell_best.{dc}.{ware}` = `{$price,$amount,$npc}` used identically in Tasks 2/3/5. `$dn_sell_pull.{dc}.{ware}` = `{$urg,$amt}` used identically in Tasks 3/4. `$dn_sell_net.{ware}` = `{$c,$t}` set in Task 2, read in Task 3.
