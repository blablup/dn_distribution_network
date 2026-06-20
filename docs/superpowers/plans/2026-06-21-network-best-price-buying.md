# Network-wide best-price buying (part A) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop surplus traders from over-paying for wares by making each DC source at the network-cheapest price-after-relay, suppressing a local buy whenever another connected DC can buy it cheaper and relay it via the collect loop.

**Architecture:** Mirror of the sell-side best-price feature. The sync loop's existing per-DC NPC scan also records each DC's cheapest reachable NPC seller into `global.$dn_buy_best`. The buy phase then suppresses any local buy whose price is beaten by another DC's cached price marked up per inter-DC hop, and adds a price-bias term to the buy score so the cheaper local seller wins among the remaining candidates.

**Tech Stack:** X4 Mission Director XML (`md/dn_core.xml`). No unit-test framework — verification is `xmllint --noout` on every edit plus in-game debug-log inspection. Reuses `global.$dn_sell_relay_discount` (default `0.10f`) as the per-hop relay cost and `gatedistance` for hop counts (same as the sell-pull code).

---

## File Structure

- `md/dn_core.xml` — all logic:
  - `DN_Do_Sync` sell-cache block (~999–1077): add `$dn_buy_best` build, integrated into the existing per-DC loop (reuses `$sb_npc`).
  - `DN_Do_Sell` BUY-PHASE (~3216–3232): add suppression gate + price-bias score.
- `CHANGELOG.md`, `TODO.md` — documentation + verification item.

No new files; no new config setting.

---

### Task 1: Build `$dn_buy_best` cache in the sync loop

**Files:**
- Modify: `md/dn_core.xml` (sell-cache block ~999–1077)

- [ ] **Step 1: Initialise the buy-best table next to the sell tables**

Anchor (`md/dn_core.xml:999-1000`):

```xml
        <set_value name="global.$dn_sell_best" exact="table[]"/>
        <set_value name="global.$dn_sell_net"  exact="table[]"/>
```

Replace with:

```xml
        <set_value name="global.$dn_sell_best" exact="table[]"/>
        <set_value name="global.$dn_sell_net"  exact="table[]"/>
        <set_value name="global.$dn_buy_best"  exact="table[]"/>
```

- [ ] **Step 2: Build the buyable-ware list (`buy_pct>0`) alongside the sellable one**

Anchor — the end of the sellable-ware filter `do_all` (`md/dn_core.xml:1011`):

```xml
          </do_all>

          <!-- Aggregierten Netz-Fuellstand je verkaufbarer Ware (fuer Sell-Pull) -->
```

Replace with:

```xml
          </do_all>

          <!-- Kaufbare Waren (buy_pct>0) fuer den Guenstigster-Verkaeufer-Cache -->
          <set_value name="$bb_wares" exact="[]"/>
          <do_all exact="$sb_keys.count" counter="$bbk">
            <set_value name="$bbw" exact="$sb_keys.{$bbk}"/>
            <do_if value="global.$dn_network_trade.{$bbw}? and @global.$dn_network_trade.{$bbw}.$buy_pct
                          and global.$dn_network_trade.{$bbw}.$buy_pct gt 0.0f">
              <append_to_list name="$bb_wares" exact="$bbw"/>
            </do_if>
          </do_all>

          <!-- Aggregierten Netz-Fuellstand je verkaufbarer Ware (fuer Sell-Pull) -->
```

- [ ] **Step 3: Initialise per-DC buy-best sub-table inside the per-DC loop**

Anchor (`md/dn_core.xml:1036`):

```xml
            <set_value name="global.$dn_sell_best.{$sbdc}" exact="table[]"/>
```

Replace with:

```xml
            <set_value name="global.$dn_sell_best.{$sbdc}" exact="table[]"/>
            <set_value name="global.$dn_buy_best.{$sbdc}" exact="table[]"/>
```

- [ ] **Step 4: Find the cheapest seller per buyable ware, reusing the in-range NPC list**

Anchor — the end of the sellable-ware inner loop, just before the per-DC loop closes (`md/dn_core.xml:1074-1075`):

```xml
              <do_if value="$sb_bp != null and $sb_bn != null">
                <set_value name="global.$dn_sell_best.{$sbdc}.{$sbw2}"
                           exact="table[$price=$sb_bp, $amount=$sb_ba, $npc=$sb_bn]"/>
              </do_if>
            </do_all>
          </do_all>
```

Replace with:

```xml
              <do_if value="$sb_bp != null and $sb_bn != null">
                <set_value name="global.$dn_sell_best.{$sbdc}.{$sbw2}"
                           exact="table[$price=$sb_bp, $amount=$sb_ba, $npc=$sb_bn]"/>
              </do_if>
            </do_all>

            <!-- Guenstigsten NPC-Verkaeufer je kaufbarer Ware in DC-Reichweite ($sb_npc) -->
            <do_all exact="$bb_wares.count" counter="$bbwj">
              <set_value name="$bbw2" exact="$bb_wares.{$bbwj}"/>
              <set_value name="$bb_cp" exact="null"/>
              <set_value name="$bb_ca" exact="0"/>
              <set_value name="$bb_cn" exact="null"/>
              <do_all exact="$sb_npc.count" counter="$bbnj">
                <set_value name="$bbnpc" exact="$sb_npc.{$bbnj}"/>
                <do_if value="not $bbnpc.exists"><continue/></do_if>
                <find_sell_offer seller="$bbnpc" wares="$bbw2" result="$bb_so"/>
                <do_if value="$bb_so == null or not @$bb_so.price"><continue/></do_if>
                <do_if value="$bb_cp == null or @$bb_so.price lt $bb_cp">
                  <set_value name="$bb_cp" exact="@$bb_so.price"/>
                  <set_value name="$bb_ca" exact="if @$bb_so.amount then $bb_so.amount else 0"/>
                  <set_value name="$bb_cn" exact="$bbnpc"/>
                </do_if>
              </do_all>
              <do_if value="$bb_cp != null and $bb_cn != null">
                <set_value name="global.$dn_buy_best.{$sbdc}.{$bbw2}"
                           exact="table[$price=$bb_cp, $amount=$bb_ca, $npc=$bb_cn]"/>
              </do_if>
            </do_all>
          </do_all>
```

(Note: cheapest uses `lt` — the mirror of the sell side's `gt` for the highest buyer.)

- [ ] **Step 5: Add the buycache log line next to the sellcache one**

Anchor (`md/dn_core.xml:1076`):

```xml
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sellcache] best-buyer Cache gebaut: ' + $sb_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
```

Replace with:

```xml
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sellcache] best-buyer Cache gebaut: ' + $sb_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][buycache] cheapest-seller Cache gebaut: ' + $bb_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
```

- [ ] **Step 6: Validate XML**

Run: `xmllint --noout "md/dn_core.xml" && echo OK`
Expected: `OK`

- [ ] **Step 7: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(buy): build per-DC cheapest-seller cache in sync loop

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 2: Suppress over-priced local buys in the buy phase

**Files:**
- Modify: `md/dn_core.xml` (BUY-PHASE, ~3223)

- [ ] **Step 1: Insert the network-cheapness suppression gate**

Anchor — the distance computation just before the score (`md/dn_core.xml:3223`):

```xml
                    <set_value name="$snpc_dist" exact="@$dc.sector.gatedistance.{$snpc_sell_st.sector}"/>
```

Replace with:

```xml
                    <!-- Netzwerk-Guenstigkeits-Gate: lokalen Kauf unterdruecken, wenn ein
                         anderer DC die Ware (nach Sprung-Aufschlag) guenstiger beziehen und
                         per Collect-Loop hierher umlagern kann. Strikt < ⇒ kein Pendeln,
                         und der einzige/guenstigste Quell-DC kauft weiterhin selbst. -->
                    <do_if value="global.$dn_buy_best? and @$npc_sell.price">
                      <set_value name="$b_loc_price" exact="@$npc_sell.price"/>
                      <set_value name="$b_disc" exact="if global.$dn_sell_relay_discount? then global.$dn_sell_relay_discount else 0.10f"/>
                      <set_value name="$b_min_eff" exact="null"/>
                      <set_value name="$b_min_dc" exact="null"/>
                      <do_all exact="global.$dn_dc_list.count" counter="$bsupi">
                        <set_value name="$b_oth" exact="global.$dn_dc_list.{$bsupi}"/>
                        <do_if value="$b_oth == $dc or not $b_oth.exists"><continue/></do_if>
                        <do_if value="not global.$dn_buy_best.{$b_oth}? or not global.$dn_buy_best.{$b_oth}.{$spware}?"><continue/></do_if>
                        <!-- Spruenge B->hier; null = nicht verbunden → ueberspringen -->
                        <set_value name="$b_hops" exact="@$b_oth.sector.gatedistance.{$dc.sector}"/>
                        <do_if value="not $b_hops?"><continue/></do_if>
                        <set_value name="$b_eff" exact="global.$dn_buy_best.{$b_oth}.{$spware}.$price * 1.0f"/>
                        <do_all exact="$b_hops" counter="$bsh">
                          <set_value name="$b_eff" exact="$b_eff * (1.0f + $b_disc)"/>
                        </do_all>
                        <do_if value="$b_min_eff == null or $b_eff lt $b_min_eff">
                          <set_value name="$b_min_eff" exact="$b_eff"/>
                          <set_value name="$b_min_dc" exact="$b_oth"/>
                        </do_if>
                      </do_all>
                      <do_if value="$b_min_eff != null and $b_min_eff lt $b_loc_price">
                        <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][buy] SUPPRESS ' + $spware.id + ' @' + $dc.name + ': lokal ' + $b_loc_price + ' > netz ' + $b_min_eff + ' @' + $b_min_dc.name" filter="error"/></do_if>
                        <continue/>
                      </do_if>
                    </do_if>

                    <set_value name="$snpc_dist" exact="@$dc.sector.gatedistance.{$snpc_sell_st.sector}"/>
```

- [ ] **Step 2: Validate XML**

Run: `xmllint --noout "md/dn_core.xml" && echo OK`
Expected: `OK`

- [ ] **Step 3: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(buy): suppress local buy when another DC sources cheaper after relay

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 3: Add a price-bias term to the buy score

**Files:**
- Modify: `md/dn_core.xml` (BUY-PHASE score, ~3226)

- [ ] **Step 1: Replace the volume/distance-only score with a price-biased score**

Anchor (`md/dn_core.xml:3226`):

```xml
                    <set_value name="$bscore" exact="[$npc_sell_avail, $spl_buy_avail].min * 1.0f / ($btotal_dist + 1)"/>
```

Replace with:

```xml
                    <!-- Preis-Bias: guenstiger als Ware-Durchschnitt → hoeherer Score.
                         Spiegelbild des Verkaufs-Bias (dort hoher Preis besser), begrenzt [0.5,2.0]. -->
                    <set_value name="$b_avg" exact="(@$spware.minprice + @$spware.maxprice) / 2"/>
                    <set_value name="$b_pbias" exact="1.0f"/>
                    <do_if value="$b_avg? and $b_avg gt 0 and @$npc_sell.price and @$npc_sell.price gt 0">
                      <set_value name="$b_pbias" exact="[[$b_avg * 1.0f / $npc_sell.price, 0.5f].max, 2.0f].min"/>
                    </do_if>
                    <set_value name="$bscore" exact="[$npc_sell_avail, $spl_buy_avail].min * 1.0f * $b_pbias / ($btotal_dist + 1)"/>
```

- [ ] **Step 2: Validate XML**

Run: `xmllint --noout "md/dn_core.xml" && echo OK`
Expected: `OK`

- [ ] **Step 3: Commit**

```bash
git add md/dn_core.xml
git commit -m "feat(buy): bias buy score toward the cheaper seller

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 4: Document the feature

**Files:**
- Modify: `CHANGELOG.md` ([Unreleased] → Added)
- Modify: `TODO.md` (Open Verifications)

- [ ] **Step 1: Add the CHANGELOG entry**

Anchor — the end of the existing "Network-wide best-price selling" bullet in `CHANGELOG.md`:

```markdown
  58 Cr while 88–89 Cr buyers were in range) and removes the per-cycle NPC rescan.
```

Replace with:

```markdown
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
```

- [ ] **Step 2: Add the TODO verification item**

Anchor — the end of the "Network best-price selling" verification block in `TODO.md`:

```markdown
  works if the target DC already has the ware allocated (NetTrade wares via auto-config).
```

Replace with:

```markdown
  works if the target DC already has the ware allocated (NetTrade wares via auto-config).

- [ ] **Network best-price buying** — verify surplus traders buy at the network-cheapest
  price (`$dn_buy_best` cache, look for `[DN][INF][buycache]`), that a DC with only an
  expensive local seller is suppressed (`[DN][INF][buy] SUPPRESS …`) when another
  connected DC can source cheaper after the per-hop markup, and that the goods then
  reach the suppressed DC via the collect loop. Confirm the 350-vs-554 field-coils
  spread no longer occurs and that the cheapest/only source DC still buys. Tune
  `$dn_sell_relay_discount` if suppression reaches too far / too short.
```

- [ ] **Step 3: Commit**

```bash
git add CHANGELOG.md TODO.md
git commit -m "docs: changelog + verification item for best-price buying

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Self-Review notes

- **Spec coverage:** Bounding rule → Task 2 (markup loop + strict `<`). `$dn_buy_best` cache → Task 1. Price-in-score → Task 3. Config reuse → Tasks 2/3 read `$dn_sell_relay_discount`. Docs → Task 4. No buy-pull table (intentionally omitted per spec; network-aggregate gate covers it). Part B (parallel sourcing) out of scope.
- **Type consistency:** `global.$dn_buy_best.{dc}.{ware}` carries `$price`/`$amount`/`$npc` everywhere (Task 1 writes, Task 2 reads `$price`). Hop count via `gatedistance` (null = unconnected → skip), matching the sell-pull convention.
- **Connectivity/safety:** suppression skips unconnected DCs (`not $b_hops?`), requires a strictly cheaper marked-up source, and re-validation at execution (existing live `find_sell_offer`) means a stale cache can only delay, never mis-trade.
```
