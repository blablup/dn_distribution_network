# v129 — One-Click DC Role Assignment + Subordinate-Group Separation

> **For agentic workers:** Implement task-by-task. This is an X4 MD/UI mod — there is no
> unit-test framework; each task's "test" is `x4validate` (static) + deploy + an in-game
> smoke check via `/x4-debug`. Steps use `- [ ]` for tracking.

**Goal:** Assign selected freighters to a DC as collector/distributor or surplus-trader in a
single right-click on the DC station, and automatically sort each DN role into its own
subordinate group (Alpha…Epsilon) for clarity.

**Architecture:** Pure additive change, mostly `md/dn_interact.xml`. A new station-context
interact branch (only on DCs, only when ships are selected) adds two actions. Their callback
establishes the native subordinate link + subordinate group via `set_object_commander`
(synchronous — no order-queue race), sets the group's assignment to `trade` (replicating the
known-good runtime state), then reuses the existing `DN_Set_Ship_Role` cue for the DN role +
`dn_collect` default order.

**Tech Stack:** X4 9.x Mission Director XML; sn/kuertee `Interact_Menu_API`; t-page 55701.

## Global Constraints

- **Stations have exactly 5 subordinate groups** (`menu_interactmenu.lua`:
  `for group = 1, isstation and 5 or 10`). Group ids 1..5 = Alpha..Epsilon.
- `set_object_commander`: `assignment` and `subordinategroupid` are **mutually exclusive**
  (schema: "ignored if assignment is supplied"). To control the group we pass
  `subordinategroupid` and set the label/behaviour separately via
  `set_subordinate_group_assignment`.
- DN routes ships via the **commander chain + `$dn_role`**, never via the native assignment —
  so the native assignment is behaviourally irrelevant to DN and only affects the group label.
  Setting it to `trade` replicates the current proven state (subordinate + trade + `dn_collect`
  default order coexist today).
- Do **not** use the `AssignCommander` order for this: its `getnewdefaultorder`
  (`internal`, not MD-settable, defaults true for player ships) would push a native default
  order that clobbers `dn_collect`, and its queued execution races with
  `DN_Set_Ship_Role`'s `cancel_all_orders`.
- Reuse `md.dn_core.DN_Set_Ship_Role` (`param="table[$ship=…, $role='transport'|'sell']"`) —
  it already sets `global.$dn_ship_roles`, `$ship.$dn_role`, the name tag,
  `cancel_all_orders` + `dn_collect` default order, and signals `DN_Save_State`.
- Call sequence per ship is fixed: **(1)** `set_object_commander` (relationship, not an order —
  survives the later `cancel_all_orders`) → **(2)** `DN_Set_Ship_Role`. Group-assignment label
  is set once after the loop.
- Free t-ids on page 55701: 132, 133 (verified via `grep`; 132..199 free).
- Version bumps to **129 / 1.2.9**.

## Group-Selection Rule (per DC + role, computed once per callback)

1. **Reuse role group:** scan groups **g = 5 → 1**; pick the first group that already contains
   a subordinate whose `$dn_role == $role`. (Keeps all collectors together, all traders
   together, even if the persisted choice was lost.)
2. **Else highest free group:** scan **g = 5 → 1**; pick the first **empty** group
   (`$dc.subordinatesingroup.{$g}.count == 0` / property absent).
3. **Else fallback (`$g == 0`):** no group control — assign with `assignment="assignment.trade"`
   so the engine groups it as today ("wie bisher der Händler-Gruppe").

---

### Task 1: Localisation strings (132/133)

**Files:**
- Modify: `t/0001.xml` (neutral EN), `t/0001-l044.xml` (EN), `t/0001-l049.xml` (DE)

**Interfaces:**
- Produces: page-55701 text ids `132` (collector assign) and `133` (surplus assign),
  consumed by Task 3's `Add_Action` `$text`.

- [ ] **Step 1: Add EN strings** to `t/0001.xml` and `t/0001-l044.xml` after id 131:

```xml
<t id="132">DN: Assign as Collector/Distributor</t>
<t id="133">DN: Assign as Surplus Trader</t>
```

- [ ] **Step 2: Add DE strings** to `t/0001-l049.xml` after id 131:

```xml
<t id="132">DN: Als Sammler/Verteiler zuweisen</t>
<t id="133">DN: Als Überschuss-Händler zuweisen</t>
```

- [ ] **Step 3: Validate** `xmllint --noout t/0001.xml t/0001-l044.xml t/0001-l049.xml`
  Expected: no output (well-formed).

- [ ] **Step 4: Commit** `git add t/ && git commit -m "feat(i18n): v129 DC assign action strings"`

---

### Task 2: Group-pick + assign callback `DN_CB_Assign_To_DC`

**Files:**
- Modify: `md/dn_interact.xml` (add one new cue near the other `DN_CB_*` callbacks)

**Interfaces:**
- Consumes: `event.param.$object` (the right-clicked DC), `event.param.$selectedplayerships`,
  `event.param.$echo` (role string `'transport'`|`'sell'`); `md.dn_core.DN_Set_Ship_Role`.
- Produces: cue `DN_CB_Assign_To_DC`, referenced by Task 3's `Add_Action $callback`.

- [ ] **Step 1: Add the callback cue.** Insert after `DN_CB_Role_Remove` (end of the
  ship-callback block):

```xml
<!-- ══ EIN-KLICK-ZUWEISUNG AN DC (v129) ══
     Rechtsklick auf DC + selektierte Schiffe → Commander+Gruppe+DN-Rolle in einem.
     $echo trägt die Rolle ('transport' | 'sell'). Gruppe nach Regel:
     1) bestehende Gruppe mit gleicher Rolle (g=5→1), 2) höchste freie Gruppe,
     3) Fallback ohne Gruppe (assignment=trade, Engine gruppiert). -->
<cue name="DN_CB_Assign_To_DC" instantiate="true">
  <conditions><event_cue_signalled/></conditions>
  <actions>
    <set_value name="$dc"   exact="event.param.$object"/>
    <set_value name="$role" exact="event.param.$echo"/>
    <set_value name="$applied" exact="0"/>

    <!-- DC absichern -->
    <set_value name="$is_dc" exact="false"/>
    <do_if value="global.$dn_dc_list? and $dc? and $dc.exists">
      <do_all exact="global.$dn_dc_list.count" counter="$d">
        <do_if value="global.$dn_dc_list.{$d}.exists and global.$dn_dc_list.{$d} == $dc">
          <set_value name="$is_dc" exact="true"/>
        </do_if>
      </do_all>
    </do_if>

    <do_if value="$is_dc and ($role == 'transport' or $role == 'sell')
                  and @event.param.$selectedplayerships.count">

      <!-- ── Gruppenwahl (einmal pro Callback) ── -->
      <set_value name="$g" exact="0"/>
      <!-- Regel 1: bestehende Gruppe mit gleicher Rolle, g=5→1 -->
      <do_all exact="5" counter="$gi">
        <set_value name="$grp" exact="6 - $gi"/>
        <do_if value="$g == 0 and $dc.subordinatesingroup.{$grp}?">
          <do_all exact="$dc.subordinatesingroup.{$grp}.count" counter="$mi">
            <set_value name="$m" exact="$dc.subordinatesingroup.{$grp}.{$mi}"/>
            <do_if value="$g == 0 and $m.exists and $m.$dn_role? and $m.$dn_role == $role">
              <set_value name="$g" exact="$grp"/>
            </do_if>
          </do_all>
        </do_if>
      </do_all>
      <!-- Regel 2: höchste freie (leere) Gruppe, g=5→1 -->
      <do_if value="$g == 0">
        <do_all exact="5" counter="$gj">
          <set_value name="$grp2" exact="6 - $gj"/>
          <do_if value="$g == 0 and (not $dc.subordinatesingroup.{$grp2}?
                        or $dc.subordinatesingroup.{$grp2}.count == 0)">
            <set_value name="$g" exact="$grp2"/>
          </do_if>
        </do_all>
      </do_if>

      <!-- ── Schiffe zuweisen ── -->
      <set_value name="$anchor" exact="null"/>
      <do_all exact="event.param.$selectedplayerships.count" counter="$s">
        <set_value name="$ship" exact="event.param.$selectedplayerships.{$s}"/>
        <do_if value="$ship? and $ship.exists and $ship.isclass.ship
                      and $ship.isplayerowned and $ship != $dc">
          <do_if value="$ship.pilot?">
            <!-- (1) Subordination + Gruppe (synchron, kein Order-Queue-Race) -->
            <do_if value="$g gt 0">
              <set_object_commander object="$ship" commander="$dc" subordinategroupid="$g"/>
            </do_if>
            <do_else>
              <set_object_commander object="$ship" commander="$dc" assignment="assignment.trade"/>
            </do_else>
            <!-- (2) DN-Rolle + dn_collect Default-Order -->
            <signal_cue_instantly cue="md.dn_core.DN_Set_Ship_Role"
              param="table[$ship=$ship, $role=$role]"/>
            <set_value name="$anchor" exact="$ship"/>
            <set_value name="$applied" exact="$applied + 1"/>
          </do_if>
          <do_else>
            <debug_text text="'[DN][INF][interact] übersprungen (kein Pilot): ' + $ship.idcode"
              filter="error"/>
          </do_else>
        </do_if>
      </do_all>

      <!-- Gruppen-Label = trade (repliziert den bekannt-guten Laufzeitzustand;
           behebt evtl. leere Gruppen-Zuweisung). Nur wenn eine Gruppe gewählt wurde. -->
      <do_if value="$g gt 0 and $anchor? and $anchor.exists">
        <set_subordinate_group_assignment object="$anchor" commander="$dc"
          subordinategroupid="$g" assignment="assignment.trade"/>
      </do_if>

      <debug_text text="'[DN][INF][interact] DC-Zuweisung: ' + $applied + ' Schiff(e) als '
        + $role + ' in Gruppe ' + $g + ' (0=Fallback) auf ' + $dc.idcode" filter="error"/>
    </do_if>
  </actions>
</cue>
```

- [ ] **Step 2: Validate** `cd tools/x4validate && uv run x4validate "<…>/dn_distribution_network"`
  Expected: exit 0, no unresolved `sel=`/reference errors for `dn_interact.xml`.

- [ ] **Step 3: Commit** `git add md/dn_interact.xml && git commit -m "feat(interact): v129 one-click DC role+group assign callback"`

---

### Task 3: Menu entries on the DC (station-context, ships selected)

**Files:**
- Modify: `md/dn_interact.xml` — `DN_Get_Actions`, the station block

**Interfaces:**
- Consumes: `$is_dc` (must be computed regardless of `$sel_count`), Task 2's
  `DN_CB_Assign_To_DC`, Task 1's t-ids 132/133.

- [ ] **Step 1: Hoist `$is_dc` detection.** Currently `$is_dc`/`$is_ref` are computed inside
  the `$obj.isclass.station and … and $sel_count == 0` branch. Move the `$is_dc` computation
  up so it runs for the station whenever `$obj.isclass.station and $obj.isplayerowned`
  (independent of `$sel_count`). Keep the existing `$sel_count == 0` block using it.

- [ ] **Step 2: Add the ships-selected branch.** Inside the station handling, after the
  existing `$sel_count == 0` DC block, add:

```xml
<!-- ══ DC + selektierte Schiffe → Ein-Klick-Rollenzuweisung (v129) ══ -->
<do_if value="$is_dc and $sel_count gt 0">
  <signal_cue_instantly cue="md.Interact_Menu_API.Add_Action"
    param="table[
      $id       = 'dn_assign_collect',
      $text     = {55701, 132},
      $section  = 'dn_actions',
      $active   = true,
      $callback = DN_CB_Assign_To_DC,
      $echo     = 'transport'
    ]"/>
  <signal_cue_instantly cue="md.Interact_Menu_API.Add_Action"
    param="table[
      $id       = 'dn_assign_sell',
      $text     = {55701, 133},
      $section  = 'dn_actions',
      $active   = true,
      $callback = DN_CB_Assign_To_DC,
      $echo     = 'sell'
    ]"/>
</do_if>
```

- [ ] **Step 3: Validate** `xmllint --noout md/dn_interact.xml` then
  `cd tools/x4validate && uv run x4validate <…>` (exit 0).

- [ ] **Step 4: Deploy** rsync mod → `$X4_EXTENSIONS/dn_distribution_network/`
  (exclude `.git docs dist .claude *.md`).

- [ ] **Step 5: Commit** `git add md/dn_interact.xml && git commit -m "feat(interact): v129 DC assign menu entries (DC-only, ships selected)"`

---

### Task 4: Version bump + changelog

**Files:**
- Modify: `content.xml` (`version="129"`, header line, changelog block), `CHANGELOG.md`

- [ ] **Step 1:** `content.xml` → `version="129"`, update the `Version : 128` header comment
  to 129/1.2.9, add a `Stand 1.2.9 (v129)` changelog block describing the feature.

- [ ] **Step 2:** `CHANGELOG.md` → add `## [1.2.9] — 2026-07-05` with an `### Added` entry:
  one-click DC role assignment + automatic subordinate-group separation
  (highest-free-group, reuse-existing-role-group, trade-group fallback when full).

- [ ] **Step 3: Commit** `git add content.xml CHANGELOG.md && git commit -m "release: v129"`
  (Do **not** push — user pushes only in-game-validated states.)

---

## In-Game Verification Checklist (`/x4-debug` after each)

- **V1 — Menu visibility:** Right-click a **DC** with 1+ freighters selected → *Distribution
  Network ►* shows "Als Sammler/Verteiler zuweisen" + "Als Überschuss-Händler zuweisen".
  Right-click a **non-DC** station → entries absent.
- **V2 — Combined assign:** One click makes the selected ships subordinate to the DC **and**
  DN collectors (name tag DN-C, `dn_collect` default order). Log:
  `[DN][INF][interact] DC-Zuweisung: N Schiff(e) als transport in Gruppe G …`.
- **V3 — Group separation:** First collector assign lands in **Epsilon (5)**; first surplus
  assign lands in **Delta (4)** (next highest free). A second collector assign joins the
  **existing** collector group (rule 1), not a new one.
- **V4 — Reuse over new:** Assign collectors, remove one, assign another → goes back into the
  same collector group.
- **V5 — Fallback when full:** On a DC whose groups 1–5 are all occupied, assign → ship still
  becomes a DN collector via the trade-group fallback (`Gruppe 0` in the log), no error.
- **V6 — Pilotless guard:** Selecting a crewless ship logs `übersprungen (kein Pilot)` and does
  not break the batch.
- **V7 — No dn_collect clobber:** After assign, the ship keeps `dn_collect` as its running/
  default order (not a native trade order) and is dispatched by the collector loop.
- **V8 — Count stability:** Right after a multi-ship assign the per-DC collector count does not
  drop low (the v128 sticky `$dn_ship_dc` cache + orphan-tick buffer already covers the
  commander-link flicker; this is the same mass-assign path).

## Risks / Open Points

- **`set_object_commander subordinategroupid` into an empty group** — assumed to create/join
  group g for a station. Verify V3; if the engine refuses an empty group id, fall back to
  `assignment=trade` then `set_subordinate_group_assignment` to relabel.
- **5-group cap** is a hard limit; fallback (rule 3) is the intended graceful degradation.
- **Existing ships already lumped in one group are not re-sorted** — feature applies to newly
  assigned ships only. An optional "re-sort existing DN ships into their groups" pass can be
  added later if wanted.
