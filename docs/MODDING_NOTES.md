# X4 Modding — Erkenntnisse (Distribution Network)

Gesammelte, hart erarbeitete Erkenntnisse aus der Entwicklung dieses Mods.
Bitte VOR dem Editieren von `md/*.xml` oder `ui/*.lua` lesen.

---

## 0. Arbeitsverzeichnis (KRITISCH)

Immer im Mod-Quellordner arbeiten (`MODS/dn_distribution_network`), **niemals** im
deployten `extensions/`-Ordner — der wird bei jedem Deploy überschrieben, Edits dort
gehen verloren.

---

## 1. MD ↔ Lua Bridge

- **MD → Lua:** `raise_lua_event` / `AddUITriggeredEvent("DN","Name")`; Lua hört via
  `RegisterEvent("DN.Name", handler)`. Daten über das Player-Blackboard übergeben
  (`SetNPCBlackboard(pid,"$Var",table)` / `GetNPCBlackboard`).
- **Verschachtelte Blackboard-Tabellen-Keys OHNE `$`-Prefix schreiben.** Die Bridge
  ergänzt das `$` beim MD-Lesen selbst.
  - FALSCH: `{ ["$ware"]=w }` → MD `$req.$ware` sucht `$$ware` → **null**
    (Log-Symptom: `Property lookup failed: ware.{null}` / `Unbekannte Kind: null`).
  - RICHTIG: `{ ware=w, kind=k, value=v }`. Defensiv beide Formen schreiben schadet nicht.
- **MD → Lua (umgekehrt):** Lua sieht Keys i.d.R. OHNE `$` (`entry.sell_pct`). Beim
  Lesen beide Formen abfragen: `entry["$sell_pct"] or entry.sell_pct`.

## 2. FFI-Sandbox — was WIRKLICH gilt

- `SetContainerStockLimitOverride` / `ClearContainerStockLimitOverride` /
  `HasContainerStockLimitOverride` funktionieren im **UI-Lua-Kontext** (alle Dateien
  aus `ui.xml`, inkl. der `RegisterEvent`-Handler die von MD via `AddUITriggeredEvent`
  ausgelöst werden). Die frühere Annahme „sandboxed, nicht nutzbar" war FALSCH.
- **Aber:** `C.Set/Has/ClearContainerStockLimitOverride` und `C.GetContainerStockLimit`
  sind von der Engine **nicht exportiert** (`nm -D X4`): Der Zugriff wirft, `pcall`
  verschluckt es, `Has` wirkt dadurch wie **immer `false`**. Für Read-Back / Auto-Erkennung die **globale** Funktion
  `HasContainerStockLimitOverride(...)` nutzen, `C.`-Variante nur als Fallback.
  (Gleiches galt für die Auto-Checkbox im Netzwerk-Handel-Tab.)
- `GetWareProductionLimit(id64, ware)` (global, nicht in cdef) liefert das effektive
  Lagerlimit (Override ODER Auto). `C.GetContainerStockLimit` liefert oft 0 → nicht nutzen.
- `GetContainerWareConsumption(id, ware, ignorestate=true)` — `ignorestate=true` nötig,
  sonst 0 bei inaktiven Modulen.

## 3. Lua-Eigenheiten / häufige Bugs

- **`a and nil or b` ergibt IMMER `b`** (weil `a and nil` → `nil`). Für Toggles nie
  `x and nil or y` nutzen, sondern `if`/`(not x) or nil`.
- Closures in Schleifen fangen die jeweilige Iterations-locale korrekt — solange die
  Variable lokal in der Schleife deklariert ist.

## 4. kuertee UI Extensions — Stations-Info-Tab

- Tab registrieren über `info_sub_menu_to_show` / `info_sub_menu_is_valid_for` /
  `info_sub_menu_create` (`menu.registerCallback`, MapMenu).
- **13-Spalten-Limit im Tab-Strip:** vor dem Einfügen in `config.infoCategories`
  zählen; der Header braucht 3 Spalten extra, also ab 10 Kategorien nicht einfügen (sonst Validation-Crash der Info-Seite).
- **`is_valid_for` für ALLE spielereigenen Stationen** zurückgeben (nicht nur einen
  Subtyp), sonst wird beim Stationswechsel der aktive Tab ungültig und das Info-Fenster
  „verschwindet". Inhaltlichen Sonderfall via Hinweistext im `create` abfangen.
- **Tab-Navigation:** am Ende `menu.createOrdersMenuHeader(frame, infoBorder, instance)`
  (V9) bzw. `(frame, instance)` (älter, per pcall testen) + `tableHeader:addConnection`
  + `tableInfo:addConnection` + `tableInfo.properties.y` positionieren. Ohne das
  verschwindet die Tab-Leiste. Auch der Fallback-Zweig braucht eigenen `addFrameBorder`.

## 5. kuertee UI Extensions — Tabellen-Optik (an SSA angeglichen)

- `infoFrame:addTable(n, {...})` IMMER mit `backgroundColor =
  Color["container_subsection_background"]` + `backgroundID="solid"` +
  `backgroundPadding=0` + explizite `width` (≈ frameWidth − 2·offset − Marge),
  sonst wirkt der Hintergrund weiß/grau-blau und Spalten sprengen die Tabelle
  („column width exceeds max table width").
- Spaltenbreiten: schmale Spalten als **feste Pixelbreite** (`setColWidth(i,px,false)`),
  EINE flexible Spalte via `setColWidthMinPercent` (füllt den Rest).
- **Interaktive Elemente brauchen echte Widgets:** Klicks feuern nur auf
  `createButton`/`createCheckBox` — NICHT auf `createText`. Interaktive Zeilen mit
  **String-ID** anlegen (`addRow("dnnt_ware_"..id, …)`), damit Identität/Selektion
  über `menu.refreshInfoFrame()` erhalten bleibt.
- **Slider-Wert sicher übernehmen:** `onSliderCellChanged` merkt den Wert laufend,
  `onSliderCellDeactivated` committet + refresht. `onSliderCellConfirm` feuert beim
  Ziehen+Loslassen NICHT zuverlässig (sonst „springt der Wert zurück"). Slider mit
  `height=config.mapRowHeight`, `max`, `maxSelect=max`, `forceArrows=true` skalieren.
- Stations-Name-Headerzeile (info_focus) in V9 OHNE `bgColor` (sonst grau-blauer
  Streifen). Kategorie-/Titelzeilen dürfen `row_title_background` (blau).
- Ware-Symbol im Text: `"\027[" .. icon .. "] " .. name`.
- `config = menu.uix_getConfig()` liefert `mapRowHeight`, `mapFontSize`,
  `infoCategories`.

## 6. Lager-Allokation (Frachtraumzuweisung) & Sync

- Allokation pro Ware = `SetContainerStockLimitOverride(station, ware, units)`.
- **Untergrenze:** das Limit NIE kleiner als der aktuelle Bestand der DC setzen,
  sonst steht die Ware > 100 % (passt physisch nicht). `units = max(berechnet, stock)`.
  Auch gestockte Waren **außerhalb** der Auto-Konfig (Mining-Output) bekommen
  mindestens `override = stock`.
- **Sync hält die Allokation prozentual gleich** über alle DCs: Ref-Anteil
  `refFrac = refLimit_m³ / refCap_m³`, auf Ziel-Kapazität umgerechnet
  (`tgtUnits = floor(refFrac · tgtCap_m³ / volume)`), dann auf den lokalen Bestand
  gefloored.
- **Auto-Konfig „Max-Anteil pro Ware" gilt nur für Container.** Feststoff = fest
  50 %/Ware, Flüssigkeit = fest 60 %/Ware (überlappende Per-Ware-Caps; X4 teilt den
  physischen Platz auf). Sonst erreichen Lager mit wenigen Waren nie 100 %.
- **Wirtschafts-getrieben (v1.2.2+):** Jede Ware, die die Spieler-Wirtschaft als
  **Produzent ODER Verbraucher** berührt (`prod > 0` **oder** `cons > 0`), bekommt
  die volle gewichts-basierte Allokation (`allocVol`). **Wichtig:** Überschuss-
  Produkte sind typ. `prod>0, cons==0` — sie sind das Haupt-Frachtgut des Netzwerks
  und MÜSSEN Headroom bekommen. Die frühere Bedingung `cons > 0` ALLEIN war ein Bug:
  Überschuss-Produkte (Antimateriewandler etc.) fielen auf `ceil(stock·1.02)` zurück →
  Henne-Ei-Deadlock (Limit≈Bestand → kein Einsammeln → Fabrik stoppt, Bild „Frachtraum
  voll"). Reine Tag-Extras (`prod==0 && cons==0`, z.B. Drohnen im „alle Waren"-Modus)
  bekommen kein gewichts-Headroom, aber den Min-Floor (s.u.).
- **Min-Floor (~1 S-Frachter):** `global.$dn_autoconfig_min_vol` (Default 5000 m³,
  konfigurierbar im Menü). Jede Ware bekommt mindestens `floor(min(minVol, capVol)/vol)`
  Einheiten — gedeckelt auf den Per-Ware-Cap der Transportgruppe (`capVol`), d.h. greift
  nur „sofern Platz da ist". Verhindert unsinnig kleine Limits (6–11 Einheiten).
  Finale Allokation = `max(allocVol-Units, minFloor-Units, ceil(stock·1.02), 1)`.
- Buy-/Sell-Limits bleiben zusätzlich für die dynamische, bedarfsbasierte Verteilung.

## 7. UX-Muster: Aktivierung gehört ins Interact-Menü

Persistente Aktivierungen (Schiffsrollen, Auto-Konfig) als **Toggle im Interact-Menü**
der jeweiligen Station/des Schiffs, nicht ins globale Optionsmenü. Muster:
`Interact_Menu_API.Add_Action` mit `$text = {page,id} + (if $on then {55701,119} /*[AKTIV]*/ else '')`,
Callback flippt das persistente Flag (`global.$… ` + `player.entity.$dn_saved_…`).
Bei Aktivierung sofort die Aktion auslösen (z.B. `signal_cue_instantly DN_Do_Sync`);
einmalige Anwendung = aktivieren + wieder deaktivieren.

## 8. Performance / Crashes

- Viele FFI-Calls in EINEM Event-Callback (Full-Station-Rescan) → Crash-Risiko.
  Einzel-Ware nachladen statt alles neu scannen; Quell-Daten cachen.
- Jeden state-ändernden FFI-Call einzeln in `pcall` kapseln, damit ein fehlschlagender
  Call die folgenden nicht überspringt.

## 9. MD-Fallen (Review 2026-12-22, alle im Log/Save belegt)

- **`$station.manager` gibt es nicht** (richtig: `tradenpc`). Hinter `?` oder `@` bleibt der
  Fehler unsichtbar.
- **`$vars` nur auf Entities** (NPC, Spieler), Cues und `global`. Auf Schiffen, Stationen und
  Baulagern: `Failed to set component…`. Stattdessen `global.$tabelle.{$objekt}`
  (überlebt Speichern/Laden) oder flache Listen auf `player.entity`.
- **`offer.price` = Gesamtpreis**, `offer.unitprice` = Stückpreis.
- **Geld × Kommazahl = 0 ct** (`Loss of data…` ist NICHT harmlos). Immer
  `(($geld)f * $faktor)ct`.
- **Die Default-Order steht nie in `orders`**: `$ship.defaultorder` prüfen, mit
  `<cancel_order order="$ship.defaultorder"/>` entfernen.
- **`event_game_loaded` feuert nicht im neuen Spiel**: zusätzlich `md.Setup.GameStart`.
- **Komponenten-IDs ändern sich bei jedem Laden.** Gespeicherte Lua-Tabellen nie mit
  `"dc"..id` verschlüsseln, sondern mit dem `idcode` (`stationKey()` in `dn_sync.lua`).
  MD-Referenzen in Listen und Tabellen sind davon nicht betroffen.
- **`$x?` ist auch bei `null` wahr.** Bei vorbelegten Variablen `$x != null` nutzen.
- **`gatedistance` ist -1 ohne Weg** (nicht null): `le $max` ist dann wahr. Nach dem Lesen
  `DN_Normalize_Distance` einbinden. -1 nie dauerhaft cachen, Tore können später öffnen.
- **Höchstens 40 Dropdowns gleichzeitig**, weitere fehlen einfach. Lange Listen über
  `DN_Page_Calc` / `DN_Page_Buttons` aufteilen.
- **UI-Schrift kennt `–` und `─` nicht** (leeres Kästchen, `[?]`; `— → ← Δ` ungeprüft): ASCII verwenden.
- **Klammern in `t/*.xml` sind Kommentare**: `(…)` wird nicht angezeigt, sichtbare Klammern
  als `\(…\)` schreiben. Lange Texte brauchen `$wordwrap=true` (Standard: aus).
- **Regeln, die der Mod selbst setzt, merken** (`$dn_saved_tr_owned`), sonst hält er sie
  später für Spielerregeln.

---

## 10. Debug & Test-Workflow

- Logging: `DebugError("[DN][…] …")` (Lua) bzw. `<debug_text … filter="error"/>` (MD).
- Log: `Documents/Egosoft/X4/<id>/debuglog.log`. Wird pro Session überschrieben →
  rechtzeitig kopieren.
- Read-Back loggen (z.B. Anzahl gesetzter Overrides), um „hat es wirklich gewirkt?"
  zu verifizieren — Schein-Erfolge (pcall true, aber Engine-No-op) sonst unsichtbar.

---

Vollständige, fortlaufend gepflegte Notizen liegen in der Claude-Memory
(`x4_modding_knowledge.md`). Diese Datei ist die repo-lokale Kurzfassung der
wichtigsten Stolpersteine.
