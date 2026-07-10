# Sync-Loop Multi-Frame Performance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Die Micro-Ruckler des DN-Ware-Sync eliminieren, indem `DN_Do_Sync` (dn_core.xml:649–1367) von einem Ein-Frame-Monolithen in eine Multi-Frame-Phasen-Maschine nach dem bewährten `DN_Do_Collect`-Muster umgebaut wird (Optionen A + D + B).

**Architecture:** Drei Stufen: (A) Redundanz raus — EIN Galaxy-Scan pro Sync statt 4+, Erreichbarkeits-Listen einmal pro DC berechnen und in allen Phasen wiederverwenden. (D) Diese Reach-Listen in Globals cachen und nur jeden 3. Zyklus / bei Invalidierung neu bauen. (B) `DN_Do_Sync` wird zum Phasen-Dispatcher (`include_actions`-Libraries pro Phase), der sich über ein 1ms-Relay (`DN_Sync_Next`) selbst weitertreibt: Start → Festpreise (1 Ware/Frame) → per-DC (Waren-Chunks/Frame, Job-Dispatch am DC-Ende) → Pull+Swap → Demand (5 Fabriken/Frame). Ergebnistabellen werden double-buffered (`$dn_sb_*`) und atomar geswappt, damit Collect/Sell-Loop nie halbfertige Caches lesen.

**Tech Stack:** X4 Mission-Director XML (md.xsd, `include_actions`/`library purpose="include_actions"` — in Vanilla verifiziert), bestehendes Lua (`ui/dn_sync.lua`) bleibt unverändert.

## Global Constraints

- **Kein Test-Framework für MD-XML.** Gate pro Task = `xmllint --noout` + `x4validate` (exit 0) + gezielte `grep`-Struktur-Checks. In-Game-Verifikation kann NUR der User (Checkpoints nach Task 2, 3 und 6).
- x4validate: `cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"` — muss vor jedem Deploy exit 0 liefern.
- Nur `My MODS/dn_distribution_network/` editieren, NIE die deployte Kopie unter `$X4_EXTENSIONS`. NIE `reference/` anfassen.
- `event.param` überlebt KEIN Relay mit `<delay>` (verifizierter Engine-Quirk, dn_core.xml:3525–3528) → aller Phasen-Zustand liegt in `global.$…`-Variablen, nie in params.
- Globals persistieren im Savegame → alle neuen Zustands-Globals müssen im Init/Load-Block (Anker: `<reset_cue cue="DN_Sync_Loop"/>`, dn_core.xml:461) zurückgesetzt werden.
- `include_actions`-Libraries teilen den Variablen-Namespace des einbindenden Cues, aber jede Phase läuft als EIGENE Cue-Instanz in einem eigenen Frame → Cue-lokale `$vars` überleben Phasen-Grenzen NICHT. Cross-Phase nur via Globals.
- Kommentarstil: Deutsch, wie im restlichen dn_core.xml.
- Commit-Konvention: `perf(sync): …`, Trailer `Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>` + `Claude-Session: https://claude.ai/code/session_018CsRLEPw7SJR34SEo1NG2L`.
- Verhaltens-Erhalt: Alle Preis-/Cache-Semantiken (Strategie-Modi 0/1/2, once-units-Gates, lokale Festpreise OHNE globalen Fallback) müssen exakt erhalten bleiben. Jede bewusste Abweichung ist im Task als „Verhaltens-Delta" markiert.

**Datei-Landkarte (alle Änderungen in EINER Datei):**
- Modify: `md/dn_core.xml` — Init-Block (~461–478), `DN_Init_Sync_Delayed` (~502), `DN_Sync_Loop` (~615), `DN_Sync_Force` (~626), `DN_Do_Sync` (649–1367), `DN_Add_DC` (~1785), `DN_Remove_DC` (~1793), `DN_Toggle_Sector_Bans` (~1962); neue Cues `DN_Sync_Request`, `DN_Sync_Next` + 5 Phasen-Libraries direkt vor `DN_Do_Sync`.
- Modify (Task 7): `docs/loops-and-intervals.md`, `docs/internals.md`, `CHANGELOG.md`, `content.xml` (Version — nur nach User-Bestätigung).
- Zeilennummern gelten für HEAD (7e21f3a). **Ab Task 2 verschieben sich Zeilen → immer über die zitierten Anker-Strings suchen, nie blind über Zeilennummern.**

**Neue Globals (Übersicht, Typen):**

| Global | Typ | Lebensdauer |
|---|---|---|
| `$dn_sync_running` / `$dn_sync_pending` | bool | Zyklus / bis Rerun |
| `$dn_sync_started` | time (player.age) | Zyklus (Watchdog) |
| `$dn_sync_phase` | int 0=idle,1=Start,2=Preise,3=perDC,4=Pull,5=Demand | Zyklus |
| `$dn_sync_frames` | int (Telemetrie) | Zyklus |
| `$dn_sync_wi` / `$dn_sync_dci` / `$dn_sync_ti` / `$dn_sync_fi` | int Indizes | Phase |
| `$dn_sync_dclist` / `$dn_sync_refdc` | Snapshot Liste/Ref | Zyklus |
| `$dn_sync_npcs` / `$dn_sync_pstations` | Listen (Galaxy-Snapshot) | Zyklus (am Ende geleert) |
| `$dn_sync_sell_wares` / `$dn_sync_buy_wares` / `$dn_sync_pr_wares` / `$dn_sync_pr_npc` | Listen | Zyklus |
| `$dn_sync_dc_tasks` / `$dn_sync_lp_prices` / `$dn_sync_lp_active` / `$dn_sync_dc_prio` | per-DC Arbeitszustand | ein DC |
| `$dn_sb_prices` / `$dn_sb_best_sell_dc` / `$dn_sb_sell_best` / `$dn_sb_buy_best` / `$dn_sb_sell_net` / `$dn_sb_sell_pull` | Build-Tabellen (Double-Buffer) | Zyklus, dann geswappt |
| `$dn_reach_npc` (DC→Liste) / `$dn_reach_maxjumps` (DC→int) / `$dn_reach_cycle` (int) / `$dn_reach_dirty` (bool) | Reach-Cache (D) | über Zyklen |

---

### Task 1: (A) Ein Galaxy-Scan + Reach einmal pro DC — verhaltens-identischer Single-Frame-Refactor

**Files:**
- Modify: `md/dn_core.xml` (nur innerhalb `DN_Do_Sync`, Zeilen 649–1367)

**Interfaces:**
- Produces: Cue-lokale `$sync_npc_st` (Liste nicht-Spieler-Stationen), `$sync_player_st` (Liste Spieler-Stationen), `$reach_by_dc` (table DC→Liste erreichbarer NPC-Stationen), `$maxjumps_by_dc` (table DC→int). Task 2 hebt genau diese in Globals.

- [ ] **Step 1: Known-Good-Snapshot (Standing Rule)**

```bash
mkdir -p "$X4_TOOLKIT/.claude/backups/known-good-pre-syncslice"
cp "$X4_MODS/dn_distribution_network/md/dn_core.xml" "$X4_TOOLKIT/.claude/backups/known-good-pre-syncslice/dn_core.xml"
```

- [ ] **Step 2: Snapshot-Block einfügen**

In `DN_Do_Sync` direkt NACH Zeile 654 (`<set_value name="$dc_list" exact="global.$dn_dc_list"/>`) einfügen:

```xml
        <!-- ═══ (A) EIN Galaxy-Scan pro Sync ══════════════════════════════
             Ersetzt die bisher 4 getrennten find_station-Scans (Festpreise,
             lokale Festpreise PRO DC, Sellcache, Demand). NPC- und Spieler-
             Stationen werden einmal getrennt eingesammelt; die Erreichbar-
             keits-Listen (Manager-Skill-Reichweite) einmal pro DC berechnet
             und von allen Phasen wiederverwendet. ═══ -->
        <set_value name="$sync_npc_st"    exact="[]"/>
        <set_value name="$sync_player_st" exact="[]"/>
        <set_value name="$reach_by_dc"    exact="table[]"/>
        <set_value name="$maxjumps_by_dc" exact="table[]"/>
        <do_if value="global.$dn_dc_list? and global.$dn_dc_list.count gt 0">
          <find_station name="$sync_all_st" space="player.galaxy" multiple="true"/>
          <do_all exact="$sync_all_st.count" counter="$sasi">
            <set_value name="$sast" exact="$sync_all_st.{$sasi}"/>
            <do_if value="not $sast.exists"><continue/></do_if>
            <do_if value="$sast.isplayerowned">
              <append_to_list name="$sync_player_st" exact="$sast"/>
            </do_if>
            <do_else>
              <append_to_list name="$sync_npc_st" exact="$sast"/>
            </do_else>
          </do_all>
          <!-- Manager-Max-Jumps + erreichbare NPC-Stationen EINMAL pro DC -->
          <do_all exact="$dc_list.count" counter="$rbi">
            <set_value name="$rbdc" exact="$dc_list.{$rbi}"/>
            <do_if value="not $rbdc.exists"><continue/></do_if>
            <set_value name="$rbmgr" exact="0"/>
            <do_if value="@$rbdc.tradenpc.skill.management">
              <set_value name="$rbmgr" exact="$rbdc.tradenpc.skill.management"/>
            </do_if>
            <set_value name="$rbmax" exact="[1, $rbmgr / 3].max"/>
            <set_value name="$maxjumps_by_dc.{$rbdc}" exact="$rbmax"/>
            <set_value name="$rblist" exact="[]"/>
            <do_all exact="$sync_npc_st.count" counter="$rbsi">
              <set_value name="$rbst" exact="$sync_npc_st.{$rbsi}"/>
              <set_value name="$rbd" exact="@$rbdc.sector.gatedistance.{$rbst.sector}"/>
              <do_if value="not $rbd?"><set_value name="$rbd" exact="0"/></do_if>
              <do_if value="$rbd le $rbmax"><append_to_list name="$rblist" exact="$rbst"/></do_if>
            </do_all>
            <set_value name="$reach_by_dc.{$rbdc}" exact="$rblist"/>
          </do_all>
        </do_if>
```

- [ ] **Step 3: Festpreise-Union ersetzen**

Zeilen 713–736 (Anker: Kommentar `<!-- Erreichbare NPC-Stationen (Vereinigung ueber alle DCs) sammeln -->` bis einschließlich dem `</do_all>` vor `<set_value name="$pr_keys"`), komplett ersetzen durch:

```xml
             <!-- Erreichbare NPC-Stationen: Vereinigung der per-DC Reach-Listen
                  (Set-Dedupe ueber Stations-Ref-Keys). Identisches Praedikat wie
                  vorher: Station zaehlt, wenn IRGENDEINE DC sie in ihrer
                  Manager-Reichweite hat. -->
             <set_value name="$pr_npc"  exact="[]"/>
             <set_value name="$pr_seen" exact="table[]"/>
             <do_all exact="$dc_list.count" counter="$pr_di">
               <set_value name="$pr_dc" exact="$dc_list.{$pr_di}"/>
               <do_if value="not $pr_dc.exists or not $reach_by_dc.{$pr_dc}?"><continue/></do_if>
               <set_value name="$pr_rl" exact="$reach_by_dc.{$pr_dc}"/>
               <do_all exact="$pr_rl.count" counter="$pr_ai">
                 <set_value name="$pr_st" exact="$pr_rl.{$pr_ai}"/>
                 <do_if value="not $pr_st.exists or $pr_seen.{$pr_st}?"><continue/></do_if>
                 <set_value name="$pr_seen.{$pr_st}" exact="true"/>
                 <append_to_list name="$pr_npc" exact="$pr_st"/>
               </do_all>
             </do_all>
```

- [ ] **Step 4: Lokale Festpreise — find_station raus**

Zeilen 906–922 (Anker: `<!-- Eigene Reichweite dieser DC -->` bis einschließlich dem `</do_all>` vor `<set_value name="$local_prices" exact="table[]"/>`), komplett ersetzen durch:

```xml
               <!-- Eigene Reichweite dieser DC: aus dem per-DC Reach-Snapshot
                    (kein eigener Galaxy-Scan pro DC mehr!) -->
               <set_value name="$lp_npc" exact="if $reach_by_dc.{$tgt_dc}? then $reach_by_dc.{$tgt_dc} else []"/>
```

- [ ] **Step 5: Sellcache — find_station + Reach-Filter raus**

(a) Zeile 1073 (`<find_station name="$sb_all_st" space="player.galaxy" multiple="true"/>` samt Kommentarzeile 1072 `<!-- Pro DC: erreichbare NPC-Stationen, bester Kaeufer je Ware -->`) ersetzen durch nur den Kommentar:

```xml
          <!-- Pro DC: erreichbare NPC-Stationen (aus Reach-Snapshot), bester Kaeufer je Ware -->
```

(b) Zeilen 1080–1094 (Anker: `<set_value name="$sb_mgr" exact="0"/>` bis einschließlich dem `</do_all>` nach `append_to_list name="$sb_npc"`), ersetzen durch:

```xml
            <set_value name="$sb_npc" exact="if $reach_by_dc.{$sbdc}? then $reach_by_dc.{$sbdc} else []"/>
```

- [ ] **Step 6: Demand — Spielerstationen-Scan + Reichweiten-Recompute raus**

(a) Zeilen 1249–1255 (Anker: `<find_station name="$dem_found_st" …/>` bis einschließlich `</do_all>` nach `append_to_list name="$dem_player_st"`), ersetzen durch:

```xml
          <set_value name="$dem_player_st" exact="[]"/>
          <do_all exact="$sync_player_st.count" counter="$dpsi">
            <append_to_list name="$dem_player_st" exact="$sync_player_st.{$dpsi}"/>
          </do_all>
```

(b) Zeilen 1304–1308 (Anker: `<set_value name="$rmgr" exact="0"/>` bis einschließlich `<set_value name="$rmax" exact="[1, $rmgr / 3].max"/>`), ersetzen durch:

```xml
              <set_value name="$rmax" exact="if $maxjumps_by_dc.{$rdc}? then $maxjumps_by_dc.{$rdc} else 1"/>
```

- [ ] **Step 7: Struktur-Check**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
# DN_Do_Sync darf nur noch EIN find_station enthalten:
sed -n '/cue name="DN_Do_Sync"/,/^    <\/cue>/p' "$X4_MODS/dn_distribution_network/md/dn_core.xml" | grep -c "find_station"
```
Expected: xmllint still, grep-Ausgabe `1`.

- [ ] **Step 8: x4validate**

```bash
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
```
Expected: exit 0, keine neuen Fehler.

- [ ] **Step 9: Commit**

```bash
cd "$X4_MODS/dn_distribution_network"
git add md/dn_core.xml
git commit -m "perf(sync): one galaxy scan per sync, per-DC reach computed once (A)"
```

---

### Task 2: (D) Reach-Cache über Syncs hinweg

**Files:**
- Modify: `md/dn_core.xml` — Snapshot-Block aus Task 1, Init-Block (~461), `DN_Sync_Force`, `DN_Add_DC`, `DN_Remove_DC`

**Interfaces:**
- Consumes: `$reach_by_dc` / `$maxjumps_by_dc` (Task 1)
- Produces: `global.$dn_reach_npc` (table DC→Liste), `global.$dn_reach_maxjumps` (table DC→int), `global.$dn_reach_cycle` (int), `global.$dn_reach_dirty` (bool). Task 3+ liest die Reach-Daten NUR noch aus diesen Globals.

- [ ] **Step 1: Snapshot-Block um Cache-Logik erweitern**

Im Task-1-Snapshot-Block: das `<do_if value="global.$dn_dc_list? and global.$dn_dc_list.count gt 0">` samt Inhalt ersetzen durch (Galaxy-Scan bleibt IMMER — Demand braucht frische Spielerstationen; gecacht werden nur die teuren Gate-Distanz-Loops):

```xml
        <do_if value="global.$dn_dc_list? and global.$dn_dc_list.count gt 0">
          <find_station name="$sync_all_st" space="player.galaxy" multiple="true"/>
          <do_all exact="$sync_all_st.count" counter="$sasi">
            <set_value name="$sast" exact="$sync_all_st.{$sasi}"/>
            <do_if value="not $sast.exists"><continue/></do_if>
            <do_if value="$sast.isplayerowned">
              <append_to_list name="$sync_player_st" exact="$sast"/>
            </do_if>
            <do_else>
              <append_to_list name="$sync_npc_st" exact="$sast"/>
            </do_else>
          </do_all>

          <!-- ═══ (D) Reach-Cache: nur jeden 3. Zyklus / bei Invalidierung neu ═══
               Manager-Skill und Stations-Universum aendern sich langsam; max.
               Staleness = 2 Sync-Intervalle (~10 min). Invalidierung setzt
               $dn_reach_dirty (DC-Add/Remove, Force-Sync, Init). -->
          <do_if value="not global.$dn_reach_cycle?"><set_value name="global.$dn_reach_cycle" exact="0"/></do_if>
          <set_value name="global.$dn_reach_cycle" exact="global.$dn_reach_cycle + 1"/>
          <set_value name="$reach_refresh" exact="false"/>
          <do_if value="not global.$dn_reach_npc?
                        or (global.$dn_reach_dirty? and global.$dn_reach_dirty)
                        or (global.$dn_reach_cycle % 3) == 1">
            <set_value name="$reach_refresh" exact="true"/>
          </do_if>
          <do_else>
            <!-- Neu registrierte DC ohne Cache-Eintrag → refresh -->
            <do_all exact="$dc_list.count" counter="$rci">
              <do_if value="$dc_list.{$rci}.exists and not global.$dn_reach_npc.{$dc_list.{$rci}}?">
                <set_value name="$reach_refresh" exact="true"/>
                <break/>
              </do_if>
            </do_all>
          </do_else>

          <do_if value="$reach_refresh">
            <do_all exact="$dc_list.count" counter="$rbi">
              <set_value name="$rbdc" exact="$dc_list.{$rbi}"/>
              <do_if value="not $rbdc.exists"><continue/></do_if>
              <set_value name="$rbmgr" exact="0"/>
              <do_if value="@$rbdc.tradenpc.skill.management">
                <set_value name="$rbmgr" exact="$rbdc.tradenpc.skill.management"/>
              </do_if>
              <set_value name="$rbmax" exact="[1, $rbmgr / 3].max"/>
              <set_value name="$maxjumps_by_dc.{$rbdc}" exact="$rbmax"/>
              <set_value name="$rblist" exact="[]"/>
              <do_all exact="$sync_npc_st.count" counter="$rbsi">
                <set_value name="$rbst" exact="$sync_npc_st.{$rbsi}"/>
                <set_value name="$rbd" exact="@$rbdc.sector.gatedistance.{$rbst.sector}"/>
                <do_if value="not $rbd?"><set_value name="$rbd" exact="0"/></do_if>
                <do_if value="$rbd le $rbmax"><append_to_list name="$rblist" exact="$rbst"/></do_if>
              </do_all>
              <set_value name="$reach_by_dc.{$rbdc}" exact="$rblist"/>
            </do_all>
            <set_value name="global.$dn_reach_npc"      exact="$reach_by_dc"/>
            <set_value name="global.$dn_reach_maxjumps" exact="$maxjumps_by_dc"/>
            <set_value name="global.$dn_reach_dirty"    exact="false"/>
            <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Reach-Cache neu gebaut (Zyklus ' + global.$dn_reach_cycle + ', ' + $dc_list.count + ' DCs, ' + $sync_npc_st.count + ' NPC-Stationen)'" filter="error"/></do_if>
          </do_if>
          <do_else>
            <set_value name="$reach_by_dc"    exact="global.$dn_reach_npc"/>
            <set_value name="$maxjumps_by_dc" exact="global.$dn_reach_maxjumps"/>
            <do_if value="$dnl ge 3"><debug_text text="'[DN][INF][sync] Reach-Cache wiederverwendet (Zyklus ' + global.$dn_reach_cycle + ')'" filter="error"/></do_if>
          </do_else>
        </do_if>
```

- [ ] **Step 2: Invalidierungs-Hooks setzen**

(a) In `DN_Sync_Force` (Anker dn_core.xml:621 `<cue name="DN_Sync_Force"`), direkt VOR `<signal_cue_instantly cue="DN_Do_Sync"/>`:

```xml
        <!-- Manueller Force-Sync arbeitet immer mit frischer Reichweite -->
        <set_value name="global.$dn_reach_dirty" exact="true"/>
```

(b) In `DN_Add_DC` (Anker: `<cue name="DN_Add_DC"`), direkt VOR `<signal_cue_instantly cue="DN_Sync_Force"/>` (~1785): gleiche Zeile einfügen (Kommentar: `<!-- Neue DC → Reach-Cache ungueltig -->`).

(c) In `DN_Remove_DC` (Anker: `<cue name="DN_Remove_DC"`): am Ende des Haupt-`<actions>`-Blocks gleiche Zeile einfügen (Kommentar: `<!-- DC entfernt → Reach-Cache ungueltig -->`).

- [ ] **Step 3: Init/Load-Reset**

Im Init-Block direkt nach `<set_value name="global.$dn_collect_next_idx" exact="1"/>` (Anker dn_core.xml:475):

```xml
        <!-- Reach-Cache nach Load frisch bauen (Refs aus dem Save nicht weiterverwenden) -->
        <set_value name="global.$dn_reach_dirty" exact="true"/>
        <set_value name="global.$dn_reach_cycle" exact="0"/>
```

- [ ] **Step 4: Validate + Commit**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network" && git add md/dn_core.xml && git commit -m "perf(sync): cross-sync reach cache, refresh every 3rd cycle + dirty hooks (D)"
```

- [ ] **Step 5: USER-CHECKPOINT 1 (In-Game)**

Deploy (`cp -r` Quelle → `$X4_EXTENSIONS/dn_distribution_network/`, User bestätigt), User testet, dann `/x4-debug`. Erwartete Log-Zeilen:
- `[DN][INF][sync] Reach-Cache neu gebaut (Zyklus 1, …)` beim ersten Sync
- Zyklus 2+3: `Reach-Cache wiederverwendet` (bei dnl≥3), Zyklus 4: wieder `neu gebaut`
- `[DN][INF][prices] Festpreise berechnet fuer N Waren (M NPC-Stationen …)` — M in gleicher Größenordnung wie vor dem Umbau
- `[DN][INF][sellcache] best-buyer Cache gebaut: …` unverändert vorhanden
- Funktional: NetTrade-Tab zeigt weiter Preise/Limits; Ruckler sollte bereits kürzer sein.

---

### Task 3: (B-1) Phasen-State-Machine + Relay + Single-Flight (grobe Granularität)

Der Monolith wird in 5 `include_actions`-Libraries zerlegt; jede Phase läuft in einem eigenen Frame (per-Ware/per-Chunk-Slicing folgt in Task 4–6). Ergebnistabellen werden ab jetzt double-buffered.

**Files:**
- Modify: `md/dn_core.xml` — `DN_Do_Sync` komplett restrukturieren; neue Cues `DN_Sync_Request`, `DN_Sync_Next`; 5 Libraries `DN_SyncPh_Start/Prices/DC/PullSwap/Demand`; Call-Sites 502/615/626/1962; Init-Block

**Interfaces:**
- Consumes: `global.$dn_reach_npc`, `$dn_reach_maxjumps` (Task 2)
- Produces: Phasen-Protokoll — `$dn_sync_phase` (1..5), Relay `DN_Sync_Next` (1ms, signal_cue → respektiert delay), Gate `DN_Sync_Request` (Single-Flight + Watchdog + pending). Build-Tabellen `$dn_sb_*`, Swap in Ph2 (Preise) bzw. Ph4 (Caches). Tasks 4–6 verfeinern NUR die Library-Inhalte, Protokoll bleibt.

- [ ] **Step 1: Gate + Relay einfügen**

Direkt VOR `<cue name="DN_Do_Sync"` (Anker Zeile 649) einfügen:

```xml
    <!-- ══════════════════════════════════════════════════════════════
         DN_Sync_Request – EINZIGER externer Einstieg in den Sync.
         Single-Flight: läuft bereits ein Zyklus, wird die Anfrage als
         pending vorgemerkt und am Zyklus-Ende genau EINMAL nachgeholt.
         Watchdog: ein >120s alter "laufender" Zyklus gilt als haengend
         (Fehler mitten in einer Phase) und wird verworfen.
    ══════════════════════════════════════════════════════════════════ -->
    <cue name="DN_Sync_Request" instantiate="true">
      <conditions><event_cue_signalled/></conditions>
      <actions>
        <set_value name="$dnl" exact="if global.$dn_debug_level? then global.$dn_debug_level else 2"/>
        <do_if value="global.$dn_sync_running? and global.$dn_sync_running
                      and global.$dn_sync_started?
                      and (player.age - global.$dn_sync_started) gt 120s">
          <do_if value="$dnl ge 1"><debug_text text="'[DN][WRN][sync] Watchdog: haengender Sync-Zyklus verworfen (Phase ' + global.$dn_sync_phase + ')'" filter="error"/></do_if>
          <set_value name="global.$dn_sync_running" exact="false"/>
        </do_if>
        <do_if value="global.$dn_sync_running? and global.$dn_sync_running">
          <set_value name="global.$dn_sync_pending" exact="true"/>
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Sync laeuft bereits – Anfrage vorgemerkt.'" filter="error"/></do_if>
        </do_if>
        <do_else>
          <set_value name="global.$dn_sync_phase" exact="1"/>
          <signal_cue_instantly cue="DN_Do_Sync"/>
        </do_else>
      </actions>
    </cue>

    <!-- MULTI-FRAME-RELAY (Muster: DN_Collect_Next) – wartet 1 Frame und
         stößt die nächste Sync-Phase an. Zustand liegt in Globals, NICHT
         in event.param (geht über <delay> verloren). -->
    <cue name="DN_Sync_Next" instantiate="true">
      <conditions><event_cue_signalled/></conditions>
      <delay min="1ms" max="1ms"/>
      <actions>
        <signal_cue_instantly cue="DN_Do_Sync"/>
      </actions>
    </cue>
```

- [ ] **Step 2: DN_Do_Sync zum Dispatcher machen**

Den kompletten `<actions>`-Inhalt von `DN_Do_Sync` (alles zwischen `<actions>` Zeile 651 und `</actions>` Zeile 1366) ausschneiden (in Step 3–7 auf die Libraries verteilt) und ersetzen durch:

```xml
      <actions>
        <set_value name="$dnl" exact="if global.$dn_debug_level? then global.$dn_debug_level else 2"/>
        <set_value name="$phase" exact="if global.$dn_sync_phase? then global.$dn_sync_phase else 1"/>
        <do_if value="global.$dn_sync_frames?">
          <set_value name="global.$dn_sync_frames" exact="global.$dn_sync_frames + 1"/>
        </do_if>
        <do_if value="$phase le 1"><include_actions ref="DN_SyncPh_Start"/></do_if>
        <do_elseif value="$phase == 2"><include_actions ref="DN_SyncPh_Prices"/></do_elseif>
        <do_elseif value="$phase == 3"><include_actions ref="DN_SyncPh_DC"/></do_elseif>
        <do_elseif value="$phase == 4"><include_actions ref="DN_SyncPh_PullSwap"/></do_elseif>
        <do_elseif value="$phase == 5"><include_actions ref="DN_SyncPh_Demand"/></do_elseif>
      </actions>
```

- [ ] **Step 3: Library DN_SyncPh_Start (Phase 1 — Guards, Snapshot, Reach, Mirrors)**

Direkt VOR `DN_Do_Sync` (nach `DN_Sync_Next`) einfügen. Enthält: Guards (alter Code 653–661), Autoconfig-Signal (669–672), Blackboard-Mirrors (684–689), den Task-1/2-Snapshot-Block (jetzt in Globals), Sell/Buy-Waren-Filter (alter Code 1033–1052) und Build-Tabellen-Init:

```xml
    <library name="DN_SyncPh_Start" purpose="include_actions">
      <actions>
        <!-- Doppel-Start im selben Frame abfangen (zwei Requests bevor
             running gesetzt war): zweite Instanz nur vormerken. -->
        <do_if value="global.$dn_sync_running? and global.$dn_sync_running">
          <set_value name="global.$dn_sync_pending" exact="true"/>
        </do_if>
        <do_elseif value="not global.$dn_ref_dc?">
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Kein Ref-DC.'" filter="error"/></do_if>
        </do_elseif>
        <do_elseif value="not global.$dn_dc_list? or global.$dn_dc_list.count lt 1">
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Keine DCs registriert – kein Sync.'" filter="error"/></do_if>
        </do_elseif>
        <do_else>
          <set_value name="global.$dn_sync_running" exact="true"/>
          <set_value name="global.$dn_sync_started" exact="player.age"/>
          <set_value name="global.$dn_sync_frames"  exact="1"/>
          <set_value name="global.$dn_sync_refdc"   exact="global.$dn_ref_dc"/>
          <!-- DC-Listen-KOPIE: DN_Add_DC haengt sonst mitten im Zyklus an
               dieselbe Listen-Ref an und verschiebt Indizes. -->
          <set_value name="global.$dn_sync_dclist" exact="[]"/>
          <do_all exact="global.$dn_dc_list.count" counter="$sdi">
            <do_if value="global.$dn_dc_list.{$sdi}.exists">
              <append_to_list name="global.$dn_sync_dclist" exact="global.$dn_dc_list.{$sdi}"/>
            </do_if>
          </do_all>
          <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>

          <!-- [HIERHER VERSCHIEBEN, unverändert: Auto-Konfig-Block alt 668–672
               (do_if global.$dn_autoconfig_in_loop … signal_cue_instantly
               DN_Auto_Configure param=global.$dn_sync_refdc — $ref_dc durch
               global.$dn_sync_refdc ersetzen)] -->
          <!-- [HIERHER VERSCHIEBEN, unverändert: Mirror-Block alt 684–689
               ($dn_prio_min_pct/$dn_prio_max_pct/$dn_respect_sector_bans)] -->
          <!-- [HIERHER VERSCHIEBEN: Task-1/2-Snapshot-Block komplett, mit
               diesen Umbenennungen: $sync_npc_st → global.$dn_sync_npcs,
               $sync_player_st → global.$dn_sync_pstations. $reach_by_dc /
               $maxjumps_by_dc bleiben lokal — Folgephasen lesen die Globals
               global.$dn_reach_npc / $dn_reach_maxjumps direkt.] -->

          <!-- Sell-/Buy-Waren-Listen einmal pro Zyklus filtern
               [Inhalt = alter Code 1033–1052, mit $sb_wares →
               global.$dn_sync_sell_wares und $bb_wares → global.$dn_sync_buy_wares;
               Guard: nur wenn global.$dn_network_trade? vorhanden, sonst leere Listen] -->
          <set_value name="global.$dn_sync_sell_wares" exact="[]"/>
          <set_value name="global.$dn_sync_buy_wares"  exact="[]"/>
          <do_if value="global.$dn_network_trade? and @global.$dn_network_trade.keys.count">
            <set_value name="$sb_keys" exact="global.$dn_network_trade.keys.list"/>
            <do_all exact="$sb_keys.count" counter="$sbk">
              <set_value name="$sbw" exact="$sb_keys.{$sbk}"/>
              <do_if value="global.$dn_network_trade.{$sbw}? and @global.$dn_network_trade.{$sbw}.$sell_pct
                            and global.$dn_network_trade.{$sbw}.$sell_pct gt 0.0f">
                <append_to_list name="global.$dn_sync_sell_wares" exact="$sbw"/>
              </do_if>
              <do_if value="global.$dn_network_trade.{$sbw}? and @global.$dn_network_trade.{$sbw}.$buy_pct
                            and global.$dn_network_trade.{$sbw}.$buy_pct gt 0.0f">
                <append_to_list name="global.$dn_sync_buy_wares" exact="$sbw"/>
              </do_if>
            </do_all>
          </do_if>

          <!-- Build-Tabellen (Double-Buffer): Live-Tabellen bleiben fuer
               Collect/Sell-Loop unangetastet bis zum Swap. -->
          <set_value name="global.$dn_sb_prices"       exact="table[]"/>
          <set_value name="global.$dn_sb_best_sell_dc" exact="table[]"/>
          <set_value name="global.$dn_sb_sell_best"    exact="table[]"/>
          <set_value name="global.$dn_sb_buy_best"     exact="table[]"/>
          <set_value name="global.$dn_sb_sell_net"     exact="table[]"/>
          <set_value name="global.$dn_sync_jobs_sent"  exact="0"/>

          <do_if value="not player.entity.$DN_SyncJobs?">
            <set_value name="player.entity.$DN_SyncJobs" exact="table[]"/>
          </do_if>
          <do_if value="not global.$dn_sync_seq?">
            <set_value name="global.$dn_sync_seq" exact="0"/>
          </do_if>

          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Zyklus-Start: ' + $dc_list.count + ' DCs, Ref: ' + global.$dn_sync_refdc.name" filter="error"/></do_if>
          <set_value name="global.$dn_sync_phase" exact="2"/>
          <set_value name="global.$dn_sync_wi"    exact="1"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_else>
      </actions>
    </library>
```

Die drei `[HIERHER VERSCHIEBEN …]`-Kommentare sind Arbeitsanweisungen an den Implementierer (Blöcke aus dem alten Monolith-Code an diese Stelle verschieben und die genannten Umbenennungen anwenden) — sie dürfen NICHT als Kommentar im Endergebnis stehen bleiben.

- [ ] **Step 4: Library DN_SyncPh_Prices (Phase 2 — Festpreise, in Task 3 noch ganzer Block in einem Frame)**

```xml
    <library name="DN_SyncPh_Prices" purpose="include_actions">
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <do_if value="global.$dn_manage_prices? and global.$dn_manage_prices == 1
                      and global.$dn_network_trade? and @global.$dn_network_trade.keys.count">
          <!-- [HIERHER VERSCHIEBEN: alter FESTPREISE-Block 710–867 (ab
               set_value $pr_margin bis einschliesslich der Abschluss-debug_text
               'Festpreise berechnet fuer'), mit diesen Ersetzungen:
                 global.$dn_managed_prices.  → global.$dn_sb_prices.
                 global.$dn_best_sell_dc.    → global.$dn_sb_best_sell_dc.
                 $reach_by_dc.               → global.$dn_reach_npc.
               (Die Union-Schleife aus Task 1 Step 3 liest jetzt den Reach-
               Cache-Global statt der Cue-lokalen Tabelle.)] -->
        </do_if>
        <!-- SWAP: Preise atomar live schalten + Blackboard-Mirror fuer Lua.
             Feature aus → leere Tabellen (Verhalten wie bisheriges
             Unconditional-Reset am Sync-Start). -->
        <set_value name="global.$dn_managed_prices" exact="global.$dn_sb_prices"/>
        <set_value name="global.$dn_best_sell_dc"  exact="global.$dn_sb_best_sell_dc"/>
        <set_value name="player.entity.$DN_ManagedPrices" exact="global.$dn_managed_prices"/>
        <set_value name="player.entity.$dn_manage_prices"
                   exact="if global.$dn_manage_prices? then global.$dn_manage_prices else 0"/>
        <set_value name="global.$dn_sync_phase" exact="3"/>
        <set_value name="global.$dn_sync_dci"   exact="1"/>
        <set_value name="global.$dn_sync_ti"    exact="0"/>
        <signal_cue cue="DN_Sync_Next"/>
      </actions>
    </library>
```

- [ ] **Step 5: Library DN_SyncPh_DC (Phase 3 — EIN DC pro Frame: lokale Preise + Sellcache + Job)**

```xml
    <library name="DN_SyncPh_DC" purpose="include_actions">
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <set_value name="$dci" exact="if global.$dn_sync_dci? then global.$dn_sync_dci else 1"/>
        <do_if value="$dci le $dc_list.count">
          <set_value name="$tgt_dc" exact="$dc_list.{$dci}"/>
          <set_value name="$ref_dc" exact="global.$dn_sync_refdc"/>
          <do_if value="$tgt_dc.exists">
            <!-- [HIERHER VERSCHIEBEN: alter per-DC-Body 886–1018 (is_prio,
                 lokale Festpreise, Job-Dispatch), Ersetzungen:
                   $reach_by_dc.{$tgt_dc} → global.$dn_reach_npc.{$tgt_dc}
                 Die do_all-Schleife alt 882–884 entfaellt (dci kommt aus dem
                 Global); continue bei not exists ersetzt der umgebende do_if.] -->

            <!-- [HIERHER VERSCHIEBEN: Sellcache-per-DC-Body alt 1077–1139
                 (set_value global.$dn_sell_best.{$sbdc} … bis Ende buy_best-
                 Schleife), Ersetzungen:
                   $sbdc                  → $tgt_dc
                   global.$dn_sell_best.  → global.$dn_sb_sell_best.
                   global.$dn_buy_best.   → global.$dn_sb_buy_best.
                   $sb_npc-Zuweisung      → aus global.$dn_reach_npc.{$tgt_dc}
                   $sb_wares              → global.$dn_sync_sell_wares
                   $bb_wares              → global.$dn_sync_buy_wares] -->

            <!-- Netz-Fuellstand: Beitrag DIESER DC aufaddieren (ersetzt die
                 alte Ware-aussen/DC-innen-Schleife 1054–1070 semantisch 1:1) -->
            <do_all exact="global.$dn_sync_sell_wares.count" counter="$sni">
              <set_value name="$snw" exact="global.$dn_sync_sell_wares.{$sni}"/>
              <do_if value="not global.$dn_sb_sell_net.{$snw}?">
                <set_value name="global.$dn_sb_sell_net.{$snw}" exact="table[$c=0, $t=0]"/>
              </do_if>
              <set_value name="$snc" exact="@$tgt_dc.cargo.{$snw}.count"/>
              <do_if value="not $snc?"><set_value name="$snc" exact="0"/></do_if>
              <set_value name="$snt" exact="@$tgt_dc.cargo.{$snw}.target"/>
              <do_if value="not $snt?"><set_value name="$snt" exact="0"/></do_if>
              <set_value name="global.$dn_sb_sell_net.{$snw}.$c" exact="global.$dn_sb_sell_net.{$snw}.$c + $snc"/>
              <set_value name="global.$dn_sb_sell_net.{$snw}.$t" exact="global.$dn_sb_sell_net.{$snw}.$t + $snt"/>
            </do_all>
          </do_if>
        </do_if>
        <!-- Weiterschalten: naechster DC im naechsten Frame, sonst Phase 4 -->
        <do_if value="$dci lt $dc_list.count">
          <set_value name="global.$dn_sync_dci" exact="$dci + 1"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_if>
        <do_else>
          <set_value name="global.$dn_sync_phase" exact="4"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_else>
      </actions>
    </library>
```

Wichtig beim Verschieben des Job-Dispatch (alt 1010–1018): bleibt am ENDE des per-DC-Blocks; `$jobs_sent`-Zähler durch `global.$dn_sync_jobs_sent` ersetzen (in Ph_Start mit `exact="0"` initialisieren, Summary-Log alt 1020 wandert als per-Zyklus-Zeile in Phase 5-Ende).

- [ ] **Step 6: Library DN_SyncPh_PullSwap (Phase 4 — Sell-Pull rechnen, alle Caches atomar swappen)**

```xml
    <library name="DN_SyncPh_PullSwap" purpose="include_actions">
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <set_value name="global.$dn_sb_sell_pull" exact="table[]"/>
        <!-- [HIERHER VERSCHIEBEN: SELL-PULL-Block alt 1151–1206 (inneres
             do_if global.$dn_sell_best? … samt Inhalt), Ersetzungen:
               global.$dn_sell_best  → global.$dn_sb_sell_best   (nur LESEN)
               global.$dn_sell_net   → global.$dn_sb_sell_net    (nur LESEN)
               global.$dn_sell_pull  → global.$dn_sb_sell_pull   (SCHREIBEN)
             Aeusseres Gate wird: do_if value="$dc_list.count gt 1 and
             global.$dn_network_trade?"] -->

        <!-- SWAP: alle vier Tabellen im SELBEN Frame live schalten →
             Collect/Sell-Loop sehen immer einen konsistenten Satz. -->
        <set_value name="global.$dn_sell_best" exact="global.$dn_sb_sell_best"/>
        <set_value name="global.$dn_buy_best"  exact="global.$dn_sb_buy_best"/>
        <set_value name="global.$dn_sell_net"  exact="global.$dn_sb_sell_net"/>
        <set_value name="global.$dn_sell_pull" exact="global.$dn_sb_sell_pull"/>
        <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sellcache] best-buyer Cache gebaut: ' + global.$dn_sync_sell_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
        <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][buycache] cheapest-seller Cache gebaut: ' + global.$dn_sync_buy_wares.count + ' Waren x ' + $dc_list.count + ' DCs'" filter="error"/></do_if>
        <set_value name="global.$dn_sync_phase" exact="5"/>
        <set_value name="global.$dn_sync_fi"    exact="0"/>
        <signal_cue cue="DN_Sync_Next"/>
      </actions>
    </library>
```

- [ ] **Step 7: Library DN_SyncPh_Demand (Phase 5 — in Task 3 noch ganzer Block + Zyklus-Ende)**

```xml
    <library name="DN_SyncPh_Demand" purpose="include_actions">
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <!-- [HIERHER VERSCHIEBEN: DEMAND-Block alt 1221–1365 komplett,
             Ersetzungen:
               $dem_player_st-Aufbau liest global.$dn_sync_pstations
               $rmax aus global.$dn_reach_maxjumps.{$rdc} (Task 1 Step 6b)
               $dc_list bleibt (kommt jetzt aus dem Snapshot)] -->

        <!-- ═══ ZYKLUS-ENDE ═══ -->
        <set_value name="$dur" exact="player.age - global.$dn_sync_started"/>
        <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Zyklus fertig: Dauer=' + $dur + ', Frames=' + global.$dn_sync_frames + ', DCs=' + $dc_list.count + ', Jobs=' + global.$dn_sync_jobs_sent" filter="error"/></do_if>
        <!-- Grosse Snapshot-Listen leeren (Save-Bloat vermeiden) -->
        <set_value name="global.$dn_sync_npcs"      exact="[]"/>
        <set_value name="global.$dn_sync_pstations" exact="[]"/>
        <set_value name="global.$dn_sync_running" exact="false"/>
        <set_value name="global.$dn_sync_phase"   exact="0"/>
        <do_if value="global.$dn_sync_pending? and global.$dn_sync_pending">
          <set_value name="global.$dn_sync_pending" exact="false"/>
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] Vorgemerkte Sync-Anfrage wird nachgeholt.'" filter="error"/></do_if>
          <signal_cue cue="DN_Sync_Request"/>
        </do_if>
      </actions>
    </library>
```

- [ ] **Step 8: Call-Sites auf DN_Sync_Request umstellen**

Vier Stellen, jeweils `cue="DN_Do_Sync"` → `cue="DN_Sync_Request"`:
1. `DN_Init_Sync_Delayed` (Anker ~502: `<signal_cue_instantly cue="DN_Do_Sync"/>`)
2. `DN_Sync_Loop` (Anker ~615)
3. `DN_Sync_Force` (Anker ~626)
4. `DN_Toggle_Sector_Bans` (Anker ~1962)

Check danach: `grep -n 'signal_cue_instantly cue="DN_Do_Sync"' md/dn_core.xml` → nur noch der Treffer in `DN_Sync_Request` und `DN_Sync_Next`.

- [ ] **Step 9: Init/Load-Reset erweitern**

Im Init-Block direkt nach den Task-2-Resets:

```xml
        <!-- Sync-State-Machine nach Load immer idle (Globals persistieren im Save;
             ein mitten im Zyklus gespeicherter Stand darf nicht weiterlaufen) -->
        <set_value name="global.$dn_sync_running" exact="false"/>
        <set_value name="global.$dn_sync_pending" exact="false"/>
        <set_value name="global.$dn_sync_phase"   exact="0"/>
        <set_value name="global.$dn_sync_npcs"      exact="[]"/>
        <set_value name="global.$dn_sync_pstations" exact="[]"/>
```

- [ ] **Step 10: Validate + Struktur-Checks + Commit**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
grep -c 'purpose="include_actions"' "$X4_MODS/dn_distribution_network/md/dn_core.xml"   # → 5
grep -c 'include_actions ref="DN_SyncPh_' "$X4_MODS/dn_distribution_network/md/dn_core.xml"  # → 5
# Kein [HIERHER VERSCHIEBEN]-Marker mehr im Code:
grep -c 'HIERHER VERSCHIEBEN' "$X4_MODS/dn_distribution_network/md/dn_core.xml"  # → 0
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network" && git add md/dn_core.xml && git commit -m "perf(sync): multi-frame phase machine + single-flight + double-buffered caches (B-1)"
```

- [ ] **Step 11: USER-CHECKPOINT 2 (In-Game) — wichtigster Test des Plans**

Deploy + Test. Erwartete Log-Sequenz pro Sync (dnl≥2):
1. `[DN][INF][sync] Zyklus-Start: N DCs, Ref: …`
2. `[DN][INF][prices] Festpreise berechnet …` (falls Feature an)
3. `[DN][INF][sellcache] best-buyer Cache gebaut …` + `[buycache] …`
4. `[DN][INF][demand] gesendet: …`
5. `[DN][INF][sync] Zyklus fertig: Dauer=…, Frames=…, DCs=…, Jobs=…` — **Frames muss ≈ 4 + N_DC sein** (Beweis, dass das Slicing greift)
6. Lua: `[dn_sync]`-Zeilen pro DC weiterhin vorhanden; `DN.SyncComplete` kommt.
7. Force-Sync-Button 2× schnell drücken → `Sync laeuft bereits – Anfrage vorgemerkt.` + genau EIN Rerun am Ende.
8. Funktional: Limits/Preise auf Nicht-Ref-DCs aktualisieren sich weiterhin; Collect-/Sell-Loop disponieren weiter (Log `[collect]`/`[sell]`).

---

### Task 4: (B-2) Festpreis-Phase per Ware slicen

**Files:**
- Modify: `md/dn_core.xml` — nur Library `DN_SyncPh_Prices`

**Interfaces:**
- Consumes: Phasen-Protokoll aus Task 3 (`$dn_sync_wi` wurde dort bereits auf 1 initialisiert)
- Produces: `global.$dn_sync_pr_wares` (gefilterte aktive Waren), `global.$dn_sync_pr_npc` (Union-NPC-Liste) — nur Phase-2-intern

- [ ] **Step 1: DN_SyncPh_Prices restrukturieren**

Kompletten `<actions>`-Inhalt ersetzen. Struktur (der `[WARE-BODY]`-Marker ist der in Task 3 verschobene alte per-Ware-Body 741–866, unverändert bis auf die dort schon gemachten Ersetzungen — er darf im Ergebnis nicht als Marker stehen bleiben):

```xml
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <set_value name="$wi" exact="if global.$dn_sync_wi? then global.$dn_sync_wi else 1"/>
        <set_value name="$pr_on" exact="global.$dn_manage_prices? and global.$dn_manage_prices == 1
                                        and global.$dn_network_trade? and @global.$dn_network_trade.keys.count"/>

        <!-- ── Phasen-EINTRITT (wi==1): aktive Waren filtern + Union bauen ── -->
        <do_if value="$wi == 1 and $pr_on">
          <set_value name="global.$dn_sync_pr_wares" exact="[]"/>
          <set_value name="$pr_keys" exact="global.$dn_network_trade.keys.list"/>
          <do_all exact="$pr_keys.count" counter="$pr_ki">
            <set_value name="$pw" exact="$pr_keys.{$pr_ki}"/>
            <set_value name="$pwc" exact="global.$dn_network_trade.{$pw}"/>
            <do_if value="not $pwc?"><continue/></do_if>
            <set_value name="$p_sell_pct"  exact="if $pwc.$sell_pct?        then $pwc.$sell_pct        else 0.0f"/>
            <set_value name="$p_buy_pct"   exact="if $pwc.$buy_pct?         then $pwc.$buy_pct         else 0.0f"/>
            <set_value name="$p_sell_once" exact="if $pwc.$sell_once_units? then $pwc.$sell_once_units else 0"/>
            <set_value name="$p_buy_once"  exact="if $pwc.$buy_once_units?  then $pwc.$buy_once_units  else 0"/>
            <do_if value="$p_sell_pct gt 0 or $p_sell_once gt 0 or $p_buy_pct gt 0 or $p_buy_once gt 0">
              <append_to_list name="global.$dn_sync_pr_wares" exact="$pw"/>
            </do_if>
          </do_all>
          <!-- Union-NPC-Liste (Task-1-Code, liest global.$dn_reach_npc) -->
          <set_value name="global.$dn_sync_pr_npc" exact="[]"/>
          <set_value name="$pr_seen" exact="table[]"/>
          <do_all exact="$dc_list.count" counter="$pr_di">
            <set_value name="$pr_dc" exact="$dc_list.{$pr_di}"/>
            <do_if value="not $pr_dc.exists or not global.$dn_reach_npc.{$pr_dc}?"><continue/></do_if>
            <set_value name="$pr_rl" exact="global.$dn_reach_npc.{$pr_dc}"/>
            <do_all exact="$pr_rl.count" counter="$pr_ai">
              <set_value name="$pr_st" exact="$pr_rl.{$pr_ai}"/>
              <do_if value="not $pr_st.exists or $pr_seen.{$pr_st}?"><continue/></do_if>
              <set_value name="$pr_seen.{$pr_st}" exact="true"/>
              <append_to_list name="global.$dn_sync_pr_npc" exact="$pr_st"/>
            </do_all>
          </do_all>
          <set_value name="global.$dn_sync_pr_set" exact="0"/>
        </do_if>

        <!-- ── EINE Ware pro Frame verarbeiten ── -->
        <do_if value="$pr_on and global.$dn_sync_pr_wares? and $wi le global.$dn_sync_pr_wares.count">
          <set_value name="$pr_margin" exact="if global.$dn_price_margin? then global.$dn_price_margin else 0.05f"/>
          <set_value name="$pr_strat"  exact="if global.$dn_price_strategy? then global.$dn_price_strategy else 0"/>
          <set_value name="$pr_npc"    exact="global.$dn_sync_pr_npc"/>
          <set_value name="$pw"  exact="global.$dn_sync_pr_wares.{$wi}"/>
          <set_value name="$pwc" exact="global.$dn_network_trade.{$pw}"/>
          <do_if value="$pwc?">
            <!-- [WARE-BODY: alter Code 745–865 ohne die want-Filter-continue-
                 Zeile 751 (Filter passierte schon beim Eintritt); schreibt in
                 global.$dn_sb_prices / global.$dn_sb_best_sell_dc; bei Set-
                 Erfolg global.$dn_sync_pr_set + 1 statt $pr_set_count + 1] -->
          </do_if>
        </do_if>

        <!-- ── Weiterschalten oder Phase abschliessen ── -->
        <do_if value="$pr_on and global.$dn_sync_pr_wares? and $wi lt global.$dn_sync_pr_wares.count">
          <set_value name="global.$dn_sync_wi" exact="$wi + 1"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_if>
        <do_else>
          <do_if value="$pr_on and $dnl ge 2"><debug_text text="'[DN][INF][prices] Festpreise berechnet fuer ' + global.$dn_sync_pr_set + ' Waren (' + global.$dn_sync_pr_npc.count + ' NPC-Stationen in Reichweite, Marge ' + (if global.$dn_price_margin? then global.$dn_price_margin else 0.05f) + ', Strategie ' + (if global.$dn_price_strategy? then global.$dn_price_strategy else 0) + ')'" filter="error"/></do_if>
          <!-- SWAP (aus Task 3 Step 4, unveraendert) -->
          <set_value name="global.$dn_managed_prices" exact="global.$dn_sb_prices"/>
          <set_value name="global.$dn_best_sell_dc"  exact="global.$dn_sb_best_sell_dc"/>
          <set_value name="player.entity.$DN_ManagedPrices" exact="global.$dn_managed_prices"/>
          <set_value name="player.entity.$dn_manage_prices"
                     exact="if global.$dn_manage_prices? then global.$dn_manage_prices else 0"/>
          <set_value name="global.$dn_sync_pr_npc" exact="[]"/>
          <set_value name="global.$dn_sync_phase" exact="3"/>
          <set_value name="global.$dn_sync_dci"   exact="1"/>
          <set_value name="global.$dn_sync_ti"    exact="0"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_else>
      </actions>
```

Verhaltens-Delta (dokumentiert, gewollt): Waren-Filter läuft beim Phasen-Eintritt statt inline pro Ware — ändert eine NetTrade-Konfig-Änderung WÄHREND der Phase (Fenster < 1s) erst der nächste Sync. Akzeptiert.

- [ ] **Step 2: Validate + Commit**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network" && git add md/dn_core.xml && git commit -m "perf(sync): price phase sliced to one ware per frame (B-2)"
```

---

### Task 5: (B-3) per-DC-Phase in Waren-Chunks slicen (vereinheitlichter Offer-Scan)

Kern-Idee: Sellcache (`find_buy_offer` für sell-Waren, `find_sell_offer` für buy-Waren) und lokale Festpreise (BEIDE Offer-Seiten pro lp-Ware) scannen dieselben eigenen Reach-NPCs. Pro (DC, Ware) wird EIN Task mit Flags gebaut; ein Scan liefert max-Kaufpreis (+Menge+NPC) und min-Verkaufspreis (+Menge+NPC) und bedient daraus Sellcache UND lokale Preise. 4 Tasks pro Frame.

**Files:**
- Modify: `md/dn_core.xml` — nur Library `DN_SyncPh_DC`

**Interfaces:**
- Consumes: `global.$dn_sync_dci`/`$dn_sync_ti` (Task 3), `global.$dn_reach_npc`, `$dn_sync_sell_wares`/`$dn_sync_buy_wares`
- Produces: unverändert `$dn_sb_sell_best`/`$dn_sb_buy_best`/`$dn_sb_sell_net` + Job-Dispatch; DC-intern `global.$dn_sync_dc_tasks` (Liste table[$w,$s,$b,$lp,$ws,$wb]), `$dn_sync_lp_prices` (table oder null), `$dn_sync_lp_active` (bool), `$dn_sync_dc_prio` (0/1)

- [ ] **Step 1: DN_SyncPh_DC komplett ersetzen**

```xml
    <library name="DN_SyncPh_DC" purpose="include_actions">
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <set_value name="$dci" exact="if global.$dn_sync_dci? then global.$dn_sync_dci else 1"/>
        <set_value name="$ti"  exact="if global.$dn_sync_ti?  then global.$dn_sync_ti  else 0"/>
        <set_value name="$dc_done" exact="false"/>

        <do_if value="$dci gt $dc_list.count">
          <set_value name="$dc_done" exact="true"/>
        </do_if>
        <do_else>
          <set_value name="$tgt_dc" exact="$dc_list.{$dci}"/>
          <do_if value="not $tgt_dc.exists">
            <!-- DC mitten im Zyklus zerstoert → ueberspringen -->
            <set_value name="global.$dn_sync_dci" exact="$dci + 1"/>
            <set_value name="global.$dn_sync_ti"  exact="0"/>
            <signal_cue cue="DN_Sync_Next"/>
          </do_if>
          <do_else>
            <set_value name="$dc_npc" exact="if global.$dn_reach_npc.{$tgt_dc}? then global.$dn_reach_npc.{$tgt_dc} else []"/>

            <!-- ══ DC-EINTRITT ($ti==0): Task-Liste + sell_net + Cache-Slots ══ -->
            <do_if value="$ti == 0">
              <set_value name="global.$dn_sb_sell_best.{$tgt_dc}" exact="table[]"/>
              <set_value name="global.$dn_sb_buy_best.{$tgt_dc}"  exact="table[]"/>
              <set_value name="global.$dn_sync_dc_prio" exact="0"/>
              <do_if value="@$tgt_dc.manager.$dn_is_prio">
                <set_value name="global.$dn_sync_dc_prio" exact="1"/>
              </do_if>
              <!-- Lokale Festpreise nur wenn Feature an UND DC markiert -->
              <set_value name="global.$dn_sync_lp_active" exact="false"/>
              <set_value name="global.$dn_sync_lp_prices" exact="null"/>
              <do_if value="global.$dn_manage_prices? and global.$dn_manage_prices == 1
                            and @$tgt_dc.manager.$dn_local_prices
                            and global.$dn_network_trade? and @global.$dn_network_trade.keys.count">
                <set_value name="global.$dn_sync_lp_active" exact="true"/>
                <set_value name="global.$dn_sync_lp_prices" exact="table[]"/>
              </do_if>

              <!-- Task-Liste: eine Zeile pro relevanter Ware.
                   $s/$b  = Sellcache/Buycache noetig (sell_pct/buy_pct > 0)
                   $lp    = lokaler Festpreis noetig (inkl. once-units-Gates!)
                   $ws/$wb= welche Preis-SEITE lokal gesetzt werden darf -->
              <set_value name="global.$dn_sync_dc_tasks" exact="[]"/>
              <do_if value="global.$dn_network_trade? and @global.$dn_network_trade.keys.count">
                <set_value name="$nt_keys" exact="global.$dn_network_trade.keys.list"/>
                <do_all exact="$nt_keys.count" counter="$tki">
                  <set_value name="$tw" exact="$nt_keys.{$tki}"/>
                  <set_value name="$twc" exact="global.$dn_network_trade.{$tw}"/>
                  <do_if value="not $twc?"><continue/></do_if>
                  <set_value name="$t_sp" exact="if $twc.$sell_pct?        then $twc.$sell_pct        else 0.0f"/>
                  <set_value name="$t_bp" exact="if $twc.$buy_pct?         then $twc.$buy_pct         else 0.0f"/>
                  <set_value name="$t_so" exact="if $twc.$sell_once_units? then $twc.$sell_once_units else 0"/>
                  <set_value name="$t_bo" exact="if $twc.$buy_once_units?  then $twc.$buy_once_units  else 0"/>
                  <set_value name="$f_ws" exact="$t_sp gt 0.0f or $t_so gt 0"/>
                  <set_value name="$f_wb" exact="$t_bp gt 0.0f or $t_bo gt 0"/>
                  <set_value name="$f_s"  exact="$t_sp gt 0.0f"/>
                  <set_value name="$f_b"  exact="$t_bp gt 0.0f"/>
                  <set_value name="$f_lp" exact="global.$dn_sync_lp_active and ($f_ws or $f_wb)"/>
                  <do_if value="not $f_s and not $f_b and not $f_lp"><continue/></do_if>
                  <append_to_list name="global.$dn_sync_dc_tasks"
                                  exact="table[$w=$tw, $s=$f_s, $b=$f_b, $lp=$f_lp, $ws=$f_ws, $wb=$f_wb]"/>
                </do_all>
              </do_if>

              <!-- sell_net-Beitrag dieser DC (Code aus Task 3 Step 5 unveraendert) -->
              <do_all exact="global.$dn_sync_sell_wares.count" counter="$sni">
                <set_value name="$snw" exact="global.$dn_sync_sell_wares.{$sni}"/>
                <do_if value="not global.$dn_sb_sell_net.{$snw}?">
                  <set_value name="global.$dn_sb_sell_net.{$snw}" exact="table[$c=0, $t=0]"/>
                </do_if>
                <set_value name="$snc" exact="@$tgt_dc.cargo.{$snw}.count"/>
                <do_if value="not $snc?"><set_value name="$snc" exact="0"/></do_if>
                <set_value name="$snt" exact="@$tgt_dc.cargo.{$snw}.target"/>
                <do_if value="not $snt?"><set_value name="$snt" exact="0"/></do_if>
                <set_value name="global.$dn_sb_sell_net.{$snw}.$c" exact="global.$dn_sb_sell_net.{$snw}.$c + $snc"/>
                <set_value name="global.$dn_sb_sell_net.{$snw}.$t" exact="global.$dn_sb_sell_net.{$snw}.$t + $snt"/>
              </do_all>
              <set_value name="$ti" exact="1"/>
            </do_if>

            <!-- ══ CHUNK: bis zu 4 Waren-Tasks in DIESEM Frame ══ -->
            <do_all exact="4" counter="$chunk_i">
              <do_if value="$ti gt global.$dn_sync_dc_tasks.count"><break/></do_if>
              <set_value name="$tk" exact="global.$dn_sync_dc_tasks.{$ti}"/>
              <set_value name="$w"  exact="$tk.$w"/>
              <set_value name="$need_bo" exact="$tk.$s or $tk.$lp"/>
              <set_value name="$need_so" exact="$tk.$b or $tk.$lp"/>
              <set_value name="$maxbuy"    exact="null"/>
              <set_value name="$maxbuy_a"  exact="0"/>
              <set_value name="$maxbuy_n"  exact="null"/>
              <set_value name="$minsell"   exact="null"/>
              <set_value name="$minsell_a" exact="0"/>
              <set_value name="$minsell_n" exact="null"/>
              <do_all exact="$dc_npc.count" counter="$ni">
                <set_value name="$npc" exact="$dc_npc.{$ni}"/>
                <do_if value="not $npc.exists"><continue/></do_if>
                <do_if value="$need_bo">
                  <find_buy_offer buyer="$npc" wares="$w" result="$bo"/>
                  <do_if value="$bo != null and @$bo.price">
                    <do_if value="$maxbuy == null or @$bo.price gt $maxbuy">
                      <set_value name="$maxbuy"   exact="@$bo.price"/>
                      <set_value name="$maxbuy_a" exact="if @$bo.amount then $bo.amount else 0"/>
                      <set_value name="$maxbuy_n" exact="$npc"/>
                    </do_if>
                  </do_if>
                </do_if>
                <do_if value="$need_so">
                  <find_sell_offer seller="$npc" wares="$w" result="$so"/>
                  <do_if value="$so != null and @$so.price">
                    <do_if value="$minsell == null or @$so.price lt $minsell">
                      <set_value name="$minsell"   exact="@$so.price"/>
                      <set_value name="$minsell_a" exact="if @$so.amount then $so.amount else 0"/>
                      <set_value name="$minsell_n" exact="$npc"/>
                    </do_if>
                  </do_if>
                </do_if>
              </do_all>
              <!-- Sellcache: bester Kaeufer (Semantik alt 1096–1115) -->
              <do_if value="$tk.$s and $maxbuy != null and $maxbuy_n != null">
                <set_value name="global.$dn_sb_sell_best.{$tgt_dc}.{$w}"
                           exact="table[$price=$maxbuy, $amount=$maxbuy_a, $npc=$maxbuy_n]"/>
              </do_if>
              <!-- Buycache: guenstigster Verkaeufer (Semantik alt 1119–1138) -->
              <do_if value="$tk.$b and $minsell != null and $minsell_n != null">
                <set_value name="global.$dn_sb_buy_best.{$tgt_dc}.{$w}"
                           exact="table[$price=$minsell, $amount=$minsell_a, $npc=$minsell_n]"/>
              </do_if>
              <!-- Lokaler Festpreis (Semantik alt 959–1005: Strategie-Referenz
                   + Fallback auf jeweils andere Seite, Klemmen auf min/max,
                   KEIN Fallback auf globalen Preis) -->
              <do_if value="$tk.$lp">
                <set_value name="$lp_margin" exact="if global.$dn_price_margin? then global.$dn_price_margin else 0.05f"/>
                <set_value name="$lp_strat"  exact="if global.$dn_price_strategy? then global.$dn_price_strategy else 0"/>
                <set_value name="$lp_minp" exact="@$w.minprice"/>
                <do_if value="not $lp_minp?"><set_value name="$lp_minp" exact="0"/></do_if>
                <set_value name="$lp_maxp" exact="@$w.maxprice"/>
                <do_if value="not $lp_maxp?"><set_value name="$lp_maxp" exact="0"/></do_if>
                <set_value name="$lp_set_sell_b" exact="false"/>
                <set_value name="$lp_set_buy_b"  exact="false"/>
                <set_value name="$lp_sellp" exact="0"/>
                <set_value name="$lp_buyp"  exact="0"/>
                <do_if value="$tk.$ws">
                  <set_value name="$lp_sref" exact="null"/>
                  <do_if value="$lp_strat == 1">
                    <set_value name="$lp_sref" exact="if $maxbuy != null then $maxbuy else $minsell"/>
                  </do_if>
                  <do_else>
                    <set_value name="$lp_sref" exact="if $minsell != null then $minsell else $maxbuy"/>
                  </do_else>
                  <do_if value="$lp_sref != null">
                    <set_value name="$lp_sellp" exact="$lp_sref * (1.0f - $lp_margin)"/>
                    <do_if value="$lp_maxp gt 0 and $lp_sellp gt $lp_maxp"><set_value name="$lp_sellp" exact="$lp_maxp"/></do_if>
                    <do_if value="$lp_sellp lt $lp_minp"><set_value name="$lp_sellp" exact="$lp_minp"/></do_if>
                    <set_value name="$lp_set_sell_b" exact="true"/>
                  </do_if>
                </do_if>
                <do_if value="$tk.$wb">
                  <set_value name="$lp_bref" exact="null"/>
                  <do_if value="$lp_strat == 0">
                    <set_value name="$lp_bref" exact="if $maxbuy != null then $maxbuy else $minsell"/>
                  </do_if>
                  <do_else>
                    <set_value name="$lp_bref" exact="if $minsell != null then $minsell else $maxbuy"/>
                  </do_else>
                  <do_if value="$lp_bref != null">
                    <set_value name="$lp_buyp" exact="$lp_bref * (1.0f + $lp_margin)"/>
                    <do_if value="$lp_maxp gt 0 and $lp_buyp gt $lp_maxp"><set_value name="$lp_buyp" exact="$lp_maxp"/></do_if>
                    <do_if value="$lp_buyp lt $lp_minp"><set_value name="$lp_buyp" exact="$lp_minp"/></do_if>
                    <set_value name="$lp_set_buy_b" exact="true"/>
                  </do_if>
                </do_if>
                <do_if value="$lp_set_sell_b or $lp_set_buy_b">
                  <set_value name="$lpwid" exact="$w.id"/>
                  <set_value name="global.$dn_sync_lp_prices.{$lpwid}"
                             exact="table[$buy=$lp_buyp, $sell=$lp_sellp, $set_buy=$lp_set_buy_b, $set_sell=$lp_set_sell_b]"/>
                </do_if>
              </do_if>
              <set_value name="$ti" exact="$ti + 1"/>
            </do_all>

            <!-- ══ Weiterschalten ══ -->
            <do_if value="$ti le global.$dn_sync_dc_tasks.count">
              <!-- Noch Tasks offen → naechster Chunk im naechsten Frame -->
              <set_value name="global.$dn_sync_ti" exact="$ti"/>
              <signal_cue cue="DN_Sync_Next"/>
            </do_if>
            <do_else>
              <!-- DC fertig → Sync-Job dispatchen (Semantik alt 1010–1018) -->
              <set_value name="global.$dn_sync_seq" exact="global.$dn_sync_seq + 1"/>
              <set_value name="$myseq" exact="global.$dn_sync_seq"/>
              <set_value name="player.entity.$DN_SyncJobs.{$myseq}"
                         exact="table[$ref=global.$dn_sync_refdc, $tgt=$tgt_dc, $prio=global.$dn_sync_dc_prio]"/>
              <do_if value="global.$dn_sync_lp_active">
                <set_value name="player.entity.$DN_SyncJobs.{$myseq}.$LocalPrices" exact="global.$dn_sync_lp_prices"/>
              </do_if>
              <raise_lua_event name="'DN.Sync'" param="$myseq"/>
              <set_value name="global.$dn_sync_jobs_sent" exact="global.$dn_sync_jobs_sent + 1"/>
              <do_if value="$dnl ge 3"><debug_text text="'[DN][INF][sync] DC ' + $dci + '/' + $dc_list.count + ' fertig: ' + $tgt_dc.name + ' (' + global.$dn_sync_dc_tasks.count + ' Waren-Tasks, lp=' + global.$dn_sync_lp_active + ')'" filter="error"/></do_if>
              <set_value name="global.$dn_sync_dci" exact="$dci + 1"/>
              <set_value name="global.$dn_sync_ti"  exact="0"/>
              <signal_cue cue="DN_Sync_Next"/>
            </do_else>
          </do_else>
        </do_if>

        <do_if value="$dc_done">
          <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][sync] DC-Sync: ' + global.$dn_sync_jobs_sent + ' Einzel-Events gesendet (von ' + $dc_list.count + ' DCs).'" filter="error"/></do_if>
          <set_value name="global.$dn_sync_phase" exact="4"/>
          <signal_cue cue="DN_Sync_Next"/>
        </do_if>
      </actions>
    </library>
```

Semantik-Erhalt-Checkliste (beim Implementieren gegen alten Code verifizieren):
- Sellcache-Gate = NUR `sell_pct > 0` ($s), Buycache-Gate = NUR `buy_pct > 0` ($b) — once-units zählen dort NICHT (wie alt 1038/1048).
- lp-Gate = `sell_pct|once > 0 OR buy_pct|once > 0` (wie alt 935–937), Scan IMMER beide Offer-Seiten (alt 945/951), Set-Seite über $ws/$wb (alt 969/984).
- Leere lp-Tabelle wird trotzdem an den Job gehängt, wenn DC markiert (Lua nutzt sie EXKLUSIV, kein globaler Fallback) — `$dn_sync_lp_active` steuert das Anhängen, nicht der Tabellen-Inhalt.
- `global.$dn_sync_jobs_sent` muss in `DN_SyncPh_Start` mit `exact="0"` initialisiert werden (falls in Task 3 noch nicht geschehen — prüfen!).

- [ ] **Step 2: Validate + Struktur-Check + Commit**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
# lp-Preisrechnung existiert nur noch 1x (in DN_SyncPh_DC), alte Kopie entfernt:
grep -c 'lp_sref' "$X4_MODS/dn_distribution_network/md/dn_core.xml"   # → 5 (nur der neue Block)
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network" && git add md/dn_core.xml && git commit -m "perf(sync): per-DC phase sliced into ware chunks, unified offer scan (B-3)"
```

---

### Task 6: (B-4) Demand-Phase chunken (5 Fabriken pro Frame)

**Files:**
- Modify: `md/dn_core.xml` — nur Library `DN_SyncPh_Demand`

**Interfaces:**
- Consumes: `global.$dn_sync_fi` (Task 3 initialisiert auf 0), `global.$dn_sync_pstations`, `$dn_reach_maxjumps`
- Produces: unverändert `$DN_DemandJobs` + `DN.CalcDemand`-Events + `DN_Demand_Propagate_Delayed`; Phase-intern `global.$dn_sync_demlist` (Kandidaten-Liste), `$dn_sync_dem_sent/_skip_dc/_skip_noinp/_skip_reach` (Zähler), `global.$dn_sync_dcset` (table DC→true)

- [ ] **Step 1: DN_SyncPh_Demand restrukturieren**

Struktur — Eintritt (fi==0) übernimmt Inflight-Gate + Kandidaten-Sammlung, dann 5 Fabriken/Frame, dann Abschluss + Zyklus-Ende:

```xml
      <actions>
        <set_value name="$dc_list" exact="global.$dn_sync_dclist"/>
        <set_value name="$fi" exact="if global.$dn_sync_fi? then global.$dn_sync_fi else 0"/>
        <set_value name="$dem_active" exact="global.$dn_demand_enabled? and global.$dn_demand_enabled gt 0
                      and $dc_list.count gt 0
                      and (not global.$dn_demand_inflight? or global.$dn_demand_inflight == false)"/>

        <!-- ── EINTRITT (fi==0): Kandidaten sammeln, Zaehler nullen ── -->
        <do_if value="$fi == 0 and $dem_active">
          <set_value name="global.$dn_demand_inflight" exact="true"/>
          <!-- [HIERHER VERSCHIEBEN: Ergebnis-Listen-Reset alt 1235–1244
               ($DN_DR_seq/facid/ware/fe, $dn_demand_fac_list/seq_list,
               $DN_DemandJobs-Init) unveraendert] -->
          <!-- Kandidaten: Spieler-Stationen aus dem Zyklus-Snapshot + optional
               Baulager (find_object hier, EINZIGER Engine-Scan dieser Phase) -->
          <set_value name="global.$dn_sync_demlist" exact="[]"/>
          <do_all exact="global.$dn_sync_pstations.count" counter="$dpsi">
            <append_to_list name="global.$dn_sync_demlist" exact="global.$dn_sync_pstations.{$dpsi}"/>
          </do_all>
          <do_if value="global.$dn_demand_use_buildstorage? and global.$dn_demand_use_buildstorage gt 0">
            <find_object name="$dem_found_bs" class="class.buildstorage" space="player.galaxy" multiple="true"/>
            <do_all exact="$dem_found_bs.count" counter="$dpbi">
              <do_if value="$dem_found_bs.{$dpbi}.isplayerowned">
                <append_to_list name="global.$dn_sync_demlist" exact="$dem_found_bs.{$dpbi}"/>
              </do_if>
            </do_all>
          </do_if>
          <!-- DC-Set fuer O(1)-Skip (ersetzt die innere DC-Schleife alt 1276–1281) -->
          <set_value name="global.$dn_sync_dcset" exact="table[]"/>
          <do_all exact="$dc_list.count" counter="$dcsi">
            <set_value name="global.$dn_sync_dcset.{$dc_list.{$dcsi}}" exact="true"/>
          </do_all>
          <set_value name="global.$dn_sync_dem_sent"       exact="0"/>
          <set_value name="global.$dn_sync_dem_skip_dc"    exact="0"/>
          <set_value name="global.$dn_sync_dem_skip_noinp" exact="0"/>
          <set_value name="global.$dn_sync_dem_skip_reach" exact="0"/>
          <set_value name="$fi" exact="1"/>
        </do_if>

        <!-- ── CHUNK: bis zu 5 Fabriken in DIESEM Frame ── -->
        <do_if value="$dem_active or ($fi gt 0 and global.$dn_sync_demlist?)">
          <do_all exact="5" counter="$dchunk">
            <do_if value="$fi gt global.$dn_sync_demlist.count"><break/></do_if>
            <set_value name="$f" exact="global.$dn_sync_demlist.{$fi}"/>
            <set_value name="$fi" exact="$fi + 1"/>
            <do_if value="not $f.exists"><continue/></do_if>
            <do_if value="global.$dn_sync_dcset.{$f}?">
              <set_value name="global.$dn_sync_dem_skip_dc" exact="global.$dn_sync_dem_skip_dc + 1"/>
              <continue/>
            </do_if>
            <!-- [HIERHER VERSCHIEBEN: per-Fabrik-Body alt 1287–1349
                 (has_resources-Check, Reichweiten-Check mit $rmax aus
                 global.$dn_reach_maxjumps.{$rdc}, Ware-Map, Job + raise_lua_event
                 DN.CalcDemand), Ersetzungen:
                   $dem_skip_noinp → global.$dn_sync_dem_skip_noinp
                   $dem_skip_reach → global.$dn_sync_dem_skip_reach
                   $dem_jobs_sent  → global.$dn_sync_dem_sent] -->
          </do_all>

          <do_if value="$fi le global.$dn_sync_demlist.count">
            <set_value name="global.$dn_sync_fi" exact="$fi"/>
            <signal_cue cue="DN_Sync_Next"/>
            <!-- WICHTIG: hier RETURN-artig enden — Zyklus-Ende erst nach der
                 letzten Fabrik. Deshalb steht das Zyklus-Ende im do_else. -->
          </do_if>
          <do_else>
            <do_if value="$dnl ge 2"><debug_text text="'[DN][INF][demand] gesendet: ' + global.$dn_sync_dem_sent + ' Jobs  | skip: ' + global.$dn_sync_dem_skip_dc + ' DCs, ' + global.$dn_sync_dem_skip_noinp + ' ohne Inputs, ' + global.$dn_sync_dem_skip_reach + ' ausser Reichweite  (gesamt: ' + global.$dn_sync_demlist.count + ')'" filter="error"/></do_if>
            <do_if value="global.$dn_sync_dem_sent gt 0">
              <signal_cue cue="DN_Demand_Propagate_Delayed"/>
            </do_if>
            <do_else>
              <set_value name="global.$dn_dc_demand"             exact="table[]"/>
              <set_value name="player.entity.$dn_factory_demand" exact="table[]"/>
              <set_value name="global.$dn_demand_inflight"       exact="false"/>
            </do_else>
            <set_value name="global.$dn_sync_demlist" exact="[]"/>
            <!-- [ZYKLUS-ENDE-Block aus Task 3 Step 7 HIERHER (unveraendert)] -->
          </do_else>
        </do_if>
        <do_else>
          <!-- Demand aus / inflight → direkt Zyklus-Ende -->
          <!-- [ZYKLUS-ENDE-Block aus Task 3 Step 7 HIERHER (identische Kopie
               vermeiden: Zyklus-Ende in eigene Library DN_SyncPh_Finish
               purpose="include_actions" auslagern und an BEIDEN Stellen per
               include_actions ref="DN_SyncPh_Finish" einbinden)] -->
        </do_else>
      </actions>
```

DRY-Anweisung aus dem letzten Marker konkret: neue Library `DN_SyncPh_Finish` (Inhalt = Zyklus-Ende-Block aus Task 3 Step 7), eingebunden an beiden Enden. Verschachteltes `include_actions` aus einer Library heraus ist zulässig (Vanilla-Muster; falls x4validate/Engine meckert: Block an beiden Stellen duplizieren und Kommentar `<!-- DUPLIKAT von DN_SyncPh_Finish-Logik -->` setzen).

- [ ] **Step 2: Validate + Commit**

```bash
xmllint --noout "$X4_MODS/dn_distribution_network/md/dn_core.xml"
grep -c 'HIERHER VERSCHIEBEN\|ZYKLUS-ENDE-Block aus' "$X4_MODS/dn_distribution_network/md/dn_core.xml"  # → 0
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network" && git add md/dn_core.xml && git commit -m "perf(sync): demand phase chunked to 5 factories per frame (B-4)"
```

- [ ] **Step 3: USER-CHECKPOINT 3 (In-Game, Voll-Regression)**

Deploy + ausgiebiger Test (idealerweise Late-Game-Save mit vielen Stationen):
1. `Zyklus fertig: Dauer=…, Frames=…` — Frames ≈ 3 + N_DC×(1+Tasks/4) + Waren + Fabriken/5; Dauer < 5s.
2. **Ruckler-Test:** Sync-Intervall im Options-Menü auf 60s stellen, in belebtem Sektor fliegen → kein spürbarer Hitch mehr zum Sync-Zeitpunkt. Danach Intervall zurückstellen.
3. Regression Sell/Buy: `[sellpull]`-Zeilen plausibel; Surplus-Trader verkaufen weiter; Collector holt weiter Waren zu unterversorgten DCs.
4. Regression lokale Festpreise: DC mit „Nur eigene Reichweite" behält abweichende Preise (NetTrade-Tab prüfen).
5. Regression Demand: `[demand] gesendet: N Jobs` > 0 bei Fabriken in Reichweite; `DN_Do_Propagate`-Log folgt ~5s später.
6. Save/Load mitten im Zyklus (F5 direkt nach `Zyklus-Start`, laden) → kein hängender Sync; nächster `DN_Sync_Loop`-Tick startet normal (Init-Reset greift).

---

### Task 7: Instrumentierung finalisieren, Doku, Release-Vorbereitung

**Files:**
- Modify: `docs/loops-and-intervals.md`, `docs/internals.md`, `CHANGELOG.md`, `content.xml` (nur mit User-Bestätigung)

- [ ] **Step 1: Doku aktualisieren**

In `docs/loops-and-intervals.md` den Sync-Loop-Abschnitt ergänzen (nach dem Muster der Collector-Loop-Beschreibung):

```markdown
## Sync Loop Detail (Multi-Frame, seit v13x)

The Ware Sync no longer runs as a single-frame monolith. Each cycle is a
phase machine spread over many frames (~1 per frame via a 1ms relay):

1. **Start** — snapshot of DC list + one galaxy station scan; reachability
   lists per DC come from a cross-cycle cache (rebuilt every 3rd cycle or
   when DCs are added/removed/force-synced).
2. **Prices** — mod-managed fixed prices, one ware per frame.
3. **Per-DC** — sell/buy best-offer caches, local prices and the Lua sync
   job for one DC, processed in chunks of 4 wares per frame.
4. **Pull+Swap** — sell-pull matrix; all result tables are double-buffered
   and swapped atomically here (consumers never see partial data).
5. **Demand** — factory demand jobs, 5 factories per frame.

Only one cycle runs at a time; extra sync requests during a cycle are
queued (single-flight) and replayed once at cycle end. A watchdog discards
cycles stuck for >120s. Cycle telemetry: `[DN][INF][sync] Zyklus fertig:
Dauer=… Frames=…` in the debug log.
```

In `docs/internals.md`: kurzen Verweis auf die Phasen-Libraries `DN_SyncPh_*` + neue Globals-Tabelle (Spalten: Global, Zweck, Lebensdauer — Inhalt aus der Übersichtstabelle dieses Plans übernehmen).

- [ ] **Step 2: CHANGELOG-Eintrag**

```markdown
## v13x
- PERF: Ware-Sync komplett auf Multi-Frame umgebaut (Phasen-Maschine nach
  Collect-Vorbild): 1 Galaxy-Scan statt 4+, Reichweiten-Cache über Zyklen,
  Festpreise 1 Ware/Frame, Sellcache/Jobs in 4-Waren-Chunks pro DC,
  Demand 5 Fabriken/Frame. Micro-Ruckler beim Stations-Sync beseitigt.
  Ergebnis-Caches double-buffered (Collect/Sell sehen nie halbe Daten),
  Single-Flight + Watchdog für Force-Syncs.
```

- [ ] **Step 3: Version-Bump (User fragen!)**

`content.xml` `version="131"` → nächste freie Version (132 falls Sector-Ware-Ban separat schon released, sonst gemeinsam klären). **Vor dem Edit User-Bestätigung einholen** (Safety-Rule: content.xml erfordert Bestätigung).

- [ ] **Step 4: Final-Validate + Commit + Abschluss**

```bash
cd "$X4_TOOLKIT/tools/x4validate" && uv run x4validate "$X4_MODS/dn_distribution_network"
cd "$X4_MODS/dn_distribution_network"
git add docs/loops-and-intervals.md docs/internals.md CHANGELOG.md content.xml
git commit -m "docs(sync): multi-frame sync loop documentation + changelog + version bump"
```

Danach Known-Good-Snapshot des getesteten Stands: `cp md/dn_core.xml "$X4_TOOLKIT/.claude/backups/known-good-sync-multiframe/dn_core.xml"`.

---

## Risiken & bewusste Verhaltens-Deltas (Gesamtübersicht)

| # | Delta | Bewertung |
|---|---|---|
| 1 | Sync-Ergebnisse erscheinen über ~1–3s verteilt statt instant (Jobs pro DC in aufeinanderfolgenden Frames) | Unkritisch bei 300s-Intervall; Lua-`srcCache` (5s) deckt die Spanne |
| 2 | Reach-Listen bis zu 2 Zyklen alt (D) | Manager-Skill/Universum ändern sich langsamer; Force-Sync erzwingt frisch |
| 3 | Waren-/DC-Konfig-Änderungen WÄHREND eines laufenden Zyklus greifen erst im nächsten (Snapshots) | Gewollt — dafür keine Race-Conditions mehr zwischen parallelen Syncs |
| 4 | Autoconfig-in-Loop läuft jetzt zuverlässig VOR den Jobs (mehrere Frames Abstand statt selbem Frame) | Verbesserung gegenüber vorher |
| 5 | Force-Sync-Spam kollabiert zu genau einem Nachlauf-Zyklus | Gewollt (Single-Flight) |
| 6 | Konsumenten (Collect/Sell) lesen bis zum Swap die Caches des VORHERIGEN Zyklus | Identisch zur bisherigen Sichtbarkeit zwischen Syncs; nie halbe Daten |

**Konfidenz:** Diagnose 95%. Muster (Relay/Globals/Single-Flight) 90% — 1:1 vom produktiv laufenden Collect-Loop übernommen, `include_actions` gegen md.xsd + Vanilla verifiziert. Restrisiko konzentriert sich auf Task 5 (Semantik-Erhalt des vereinheitlichten Scans) — dafür die Semantik-Checkliste + User-Checkpoint 3.
