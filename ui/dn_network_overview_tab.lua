-- ============================================================
-- Distribution Network – dn_network_overview_tab.lua
--
-- Fuegt der "Mein Besitz"-Karte (Property Owned, linkes Map-Menue)
-- einen eigenen Tab "DN Netzwerk" hinzu (NICHT auf Stationsbasis,
-- sondern in der Stations-Uebersicht – analog ware_overview_tab /
-- production_stations_tab).
--
-- PHASE 1 (dieser Stand):
--   * Alle DC-Stationen mit Belegung nach Frachttyp (Container/Fest/Fluessig)
--   * Aggregierte Belegung der Sammler/Verteiler (Rolle 'transport')
--   * Aggregierte Belegung der Ueberschuss-Haendler (Rolle 'sell')
--
-- PHASE 2 (dieser Stand): Gewinn/Verlust aus dem X4-Transaktions-Log,
--   Zeitfenster Stunde/Tag/Woche umschaltbar:
--     * Pro DC-Station: Unter-Abschnitt "Gewinn/Verlust (NPC-Handel)" —
--       nur externe NPC-Trades (interne DC<->DC-Umverteilung gefiltert).
--     * Ueberschuss-Haendler aggregiert: P/L aus dem Log der Haendler-Schiffe
--       (Rolle 'sell'). Top-5-Waren, P/L pro Frachttyp, P/L gesamt.
--
-- Datenquellen (read-only):
--   * DC-Liste     : GetNPCBlackboard(player, "$dn_saved_dcs")
--   * Schiffsrollen: GetNPCBlackboard(player, "$dn_saved_ship_roles")
--                    -> Liste von table[$ship=<comp>, $role='transport'|'sell']
--                    (gespiegelt aus global.$dn_ship_roles in DN_Save_State)
--   * Belegung     : C.GetCargoTransportTypes(id64, ...) -> StorageInfo[]
--
-- Pattern: kuertee UI Extensions MapMenu-Callbacks (Vorbild:
--   ware_overview_tab.lua / production_stations_tab.lua).
-- Hinweis: ffi-Symbole (StorageInfo, GetCargoTransportTypes, GetPlayerID)
--   werden von dn_sync.lua deklariert (laedt VOR dieser Datei via ui.xml).
-- ============================================================

local ffi = require("ffi")
local C   = ffi.C

-- *** Konstanten ***

local MODE     = "dnNetworkOverview"
local TAB_ICON = "dn_network"   -- eigenes Mod-Icon (libraries/icons.xml)

-- Transport-Typ-Reihenfolge + deutsche Anzeigenamen.
-- Schluessel = Transport-Tag wie vom Spiel geliefert.
local TRANSPORT_ORDER = { "container", "solid", "liquid", "condensate" }
-- Umlaut als UTF-8-Byte-Escape, damit die Datei unabhaengig von der
-- Editor-Kodierung korrekt rendert ("\195\188" = ü).
local TRANSPORT_NAME  = {
    container  = "Container",
    solid      = "Fest",
    liquid     = "Fl\195\188ssig",   -- Flüssig
    condensate = "Kondensat",
}

-- Mode-Key des production_stations_tab (zur Positionierung, falls geladen).
local PST_MODE = "productionStations"
local WOT_MODE = "wareOverview"

-- *** Modul-Tabelle ***

local dno = {
    menuMap       = nil,
    menuMapConfig = {},
    playerId      = nil,

    -- Daten-Cache (alle N Renders neu, oder bei Listen-Aenderung)
    dataRefreshInterval = 3,
    dataCache           = nil,  -- { turnCounter, hash, data }

    -- Aufgeklappte Stationen + Unter-Abschnitte (Key = tostring(id64) -> true)
    expandedStations = {},
    expandedFracht   = {},   -- Unter-Abschnitt "Belegung nach Frachttyp"
    expandedWaren    = {},   -- Unter-Abschnitt "Waren" (pro-Ware-Statistik)
    expandedShips    = {},   -- Unter-Abschnitt "Transporter" (Rolle x Frachttyp)
    expandedTraders  = {},   -- Unter-Abschnitt "Zugewiesene Haendler" (Einzelschiffe)
    expandedStationPL = {},        -- Unter-Abschnitt "Gewinn/Verlust" (Station)
    expandedStationPLnpc = {},     -- darin: "NPC-Handel"-Total aufgeklappt -> Waren
    expandedStationPLtrader = {},  -- darin: "Ueberschuss-Haendler"-Total -> Waren
    expandedSellPL = false,        -- globaler Ueberschuss-Haendler-P/L-Total -> Waren

    -- Zeitfenster fuer Gewinn/Verlust-Statistik ("hour"|"day"|"week").
    plWindow = "hour",
}

-- Zeitfenster (Sekunden) fuer das Transaktions-Log. GetCurrentGameTime liefert
-- Sekunden; zoom in helper.lua ist Minuten -> hier direkt Sekunden.
local PL_WINDOWS = { hour = 3600, day = 86400, week = 604800 }
local PL_WINDOW_ORDER = {
    { key = "hour", label = "Stunde" },
    { key = "day",  label = "Tag"    },
    { key = "week", label = "Woche"  },
}

-- *** Logging ***

local function log(msg)
    if type(DebugError) == "function" then
        DebugError("[DN][nov] " .. tostring(msg))
    end
end

-- *** ID-Konversion (analog dn_nettrade_tab.lua) ***

local function toID64(value)
    if value == nil then return 0 end
    local t = type(value)
    if t == "number" then return value end
    if t == "cdata"  then return tonumber(value) or ConvertStringTo64Bit(tostring(value)) end
    if t == "userdata" or t == "string" then
        local s   = tostring(value)
        local num = s:match("ID:%s*(%d+)")
        if num then return tonumber(num) end
        return ConvertStringTo64Bit(s)
    end
    return 0
end

-- *** Formatierung ***

local function fmtInt(n)
    return ConvertIntegerString(Helper.round(n or 0), true, 0, true, false)
end

-- Belegungs-String "12.345 / 50.000 m\194\179 (25%)" inkl. Farbcode nach Fuellgrad.
-- WICHTIG: m\194\179 = UTF-8 (0xC2 0xB3) fuer "m\195\179"; 0xC3 0xB3 waere faelschlich "\195\179".
local CUBIC = " m\194\179"  -- " m³" (U+00B3 SUPERSCRIPT THREE)

local function pctColor(pct)
    if pct >= 90 then return Color["text_error"]    or Color["text_normal"]
    elseif pct >= 70 then return Color["text_warning"] or Color["text_normal"]
    else return Color["text_normal"] end
end

local function fillText(used, cap)
    if (cap or 0) <= 0 then return "--" end
    local pct = used / cap * 100
    local col = pctColor(pct)
    return Helper.convertColorToText(col)
        .. fmtInt(used) .. " / " .. fmtInt(cap) .. CUBIC
        .. " (" .. string.format("%.0f", pct) .. "%)\027X"
end

-- Geld-String mit Vorzeichen + Farbe (gruen=Gewinn, rot=Verlust).
-- c ist bereits in Credits (money/100 aus dem Transaktions-Log).
local function fmtMoney(c)
    c = Helper.round(c or 0)
    local col = (c >= 0) and (Color["text_positive"] or Color["text_normal"])
                          or (Color["text_negative"] or Color["text_normal"])
    local s
    local ok = pcall(function() s = ConvertMoneyString(c, false, true, nil, true) end)
    if not ok or not s then s = tostring(c) end
    return Helper.convertColorToText(col) .. s .. " Cr\027X"
end

-- Signierte, eingefaerbte Stueckzahl-Aenderung: "+1.234" (gruen) / "-567" (rot)
-- / "0" (neutral). Fuer die Bestandsaenderungs-Spalte.
local function fmtDelta(n)
    n = Helper.round(n or 0)
    if n == 0 then return "0" end
    local col = (n > 0) and (Color["text_positive"] or Color["text_normal"])
                        or (Color["text_negative"] or Color["text_normal"])
    local sign = (n > 0) and "+" or "-"
    return Helper.convertColorToText(col) .. sign .. fmtInt(math.abs(n)) .. "\027X"
end

-- Label des aktuell gewaehlten Gewinn/Verlust-Zeitfensters ("Stunde"|"Tag"|"Woche").
local function windowLabel()
    for _, w in ipairs(PL_WINDOW_ORDER) do
        if w.key == dno.plWindow then return w.label end
    end
    return ""
end

-- Kompakter Prozent-String fuer DC-Spalten: "25%" eingefaerbt, "--" falls keine Kapazitaet.
local function pctText(used, cap)
    if (cap or 0) <= 0 then return "--" end
    local pct = used / cap * 100
    local col = pctColor(pct)
    return Helper.convertColorToText(col) .. string.format("%.0f", pct) .. "%\027X"
end

-- *** Blackboard-Reader ***

--- DC-Liste (Liste von 64-Bit-IDs) aus dem Blackboard.
local function getDCList()
    if not dno.playerId then return {} end
    local saved = GetNPCBlackboard(dno.playerId, "$dn_saved_dcs")
    if type(saved) ~= "table" then return {} end
    local result = {}
    for i = 1, #saved do
        local id = toID64(saved[i])
        if id and id ~= 0 then result[#result + 1] = id end
    end
    return result
end

--- Schiffsrollen aus dem Blackboard.
--- Liefert { transport = { id64, ... }, sell = { id64, ... }, byId = { [id64]='transport'|'sell' } }.
---
--- Primaer ueber zwei PARALLELE FLACHE Listen ($dn_saved_role_ships +
--- $dn_saved_role_kinds, per Index gezippt) — die Liste-von-Tables-Variante
--- ($dn_saved_ship_roles) ueberlebt die Blackboard-Bruecke nicht zuverlaessig
--- (nur 1 von N Eintraegen kommt an). Fallback auf die alte Liste, falls die
--- neuen flachen Listen (noch) nicht im Save existieren.
local function getShipRoles()
    local out = { transport = {}, sell = {}, byId = {}, idleSet = {} }
    if not dno.playerId then return out end

    -- Set der gerade untaetigen Rollen-Schiffe (Snapshot vom letzten DN_Save_State).
    local idle = GetNPCBlackboard(dno.playerId, "$dn_saved_idle_ships")
    if type(idle) == "table" then
        for i = 1, #idle do
            local iid = toID64(idle[i])
            if iid and iid ~= 0 then out.idleSet[iid] = true end
        end
    end

    local function add(id, role)
        if not id or id == 0 then return end
        if role == "transport" then
            out.transport[#out.transport + 1] = id
            out.byId[id] = "transport"
        elseif role == "sell" then
            out.sell[#out.sell + 1] = id
            out.byId[id] = "sell"
        end
    end

    -- Primaer: parallele flache Listen.
    local ships = GetNPCBlackboard(dno.playerId, "$dn_saved_role_ships")
    local kinds = GetNPCBlackboard(dno.playerId, "$dn_saved_role_kinds")
    if type(ships) == "table" and type(kinds) == "table" and #ships > 0 then
        for i = 1, #ships do
            add(toID64(ships[i]), kinds[i])
        end
        return out
    end

    -- Fallback: alte Liste-von-Tables.
    local saved = GetNPCBlackboard(dno.playerId, "$dn_saved_ship_roles")
    if type(saved) ~= "table" then return out end
    for i = 1, #saved do
        local e = saved[i]
        if type(e) == "table" then
            add(toID64(e.ship or e["$ship"]), e.role or e["$role"])
        end
    end
    return out
end

-- *** Belegung nach Frachttyp ***

--- Liefert pro Transport-Typ { name=<spielname>, capacity, spaceUsed } fuer ein
--- beliebiges Cargo-faehiges Objekt (Station oder Schiff).
local function collectTransportTypes(id64)
    local result = {}
    if not id64 or id64 == 0 then return result end
    local ok = pcall(function()
        local n = tonumber(C.GetNumCargoTransportTypes(id64, true)) or 0
        if n <= 0 then return end
        local buf = ffi.new("StorageInfo[?]", n)
        n = tonumber(C.GetCargoTransportTypes(buf, n, id64, true, false)) or 0
        for i = 0, n - 1 do
            local tr = ffi.string(buf[i].transport)
            result[tr] = {
                name      = ffi.string(buf[i].name),
                capacity  = tonumber(buf[i].capacity)  or 0,
                spaceUsed = tonumber(buf[i].spaceused) or 0,
            }
        end
    end)
    if not ok then return {} end
    return result
end

--- Aggregiert collectTransportTypes ueber eine Liste von Objekt-IDs.
--- Liefert { [transport] = { capacity, spaceUsed } } plus count = Anzahl Objekte mit Cargo.
local function aggregateTransportTypes(idList)
    local agg   = {}
    local count = 0
    for _, id in ipairs(idList) do
        local types = collectTransportTypes(id)
        local hadAny = false
        for tr, info in pairs(types) do
            if not agg[tr] then agg[tr] = { capacity = 0, spaceUsed = 0 } end
            agg[tr].capacity  = agg[tr].capacity  + (info.capacity  or 0)
            agg[tr].spaceUsed = agg[tr].spaceUsed + (info.spaceUsed or 0)
            hadAny = true
        end
        if hadAny then count = count + 1 end
    end
    return agg, count
end

--- Primaerer Transport-Typ eines Cargo-Objekts = Typ mit groesster Kapazitaet.
--- Liefert "container" | "solid" | "liquid" | "condensate" (Default "container").
--- Hinweis: MUSS nach collectTransportTypes definiert sein (lokale Funktion).
local function primaryTransport(id64)
    local types = collectTransportTypes(id64)
    local best, bestCap = nil, -1
    for tr, info in pairs(types) do
        local cap = info.capacity or 0
        if cap > bestCap then best, bestCap = tr, cap end
    end
    return best or "container"
end

--- Zaehlt der DC-Station zugeordnete Transporter nach Rolle x Frachttyp.
--- Nutzt GetSubordinates(dcLuaId, nil, true) (rekursiv) und klassifiziert jedes
--- Schiff per roleById (transport/sell) und primaerem Frachttyp.
--- Liefert { transport = {<tr>=n,...,total=n}, sell = {...} }.
local function collectStationShips(dcLuaId, roleById, idleSet)
    idleSet = idleSet or {}
    local counts = {
        transport = { total = 0, idle = 0, idleByType = {} },
        sell      = { total = 0, idle = 0, idleByType = {} },
    }
    if not dcLuaId then return counts end
    local subs
    local ok = pcall(function() subs = GetSubordinates(dcLuaId, nil, true) end)
    if not ok or type(subs) ~= "table" then return counts end

    for _, sub in ipairs(subs) do
        local id = 0
        pcall(function() id = tonumber(ConvertIDTo64Bit(sub)) or 0 end)
        if id == 0 then id = toID64(sub) end
        local role = roleById[id]
        if role == "transport" or role == "sell" then
            local tr = primaryTransport(id)
            local bucket = counts[role]
            bucket[tr]   = (bucket[tr] or 0) + 1
            bucket.total = bucket.total + 1
            if idleSet[id] then
                bucket.idle = bucket.idle + 1
                bucket.idleByType[tr] = (bucket.idleByType[tr] or 0) + 1
            end
        end
    end
    return counts
end

--- Pro-Ware-Statistik einer Station (nur on-demand fuer aufgeklappte "Waren").
--- Liefert sortierte Liste { id, name, icon, transport, stock, limit, stockPct }.
--- Analog dn_nettrade_tab.collectStationWares, aber schlank (nur Anzeige).
local function collectStationWares(station64)
    local arr = {}
    if not station64 or station64 == 0 then return arr end
    local luaID = ConvertStringToLuaID(tostring(station64))
    local products, tradewares, cargo
    local ok = pcall(function()
        products, tradewares, cargo = GetComponentData(luaID, "products", "tradewares", "cargo")
    end)
    if not ok then return arr end
    if type(products)   ~= "table" then products   = {} end
    if type(tradewares) ~= "table" then tradewares = {} end
    if type(cargo)      ~= "table" then cargo      = {} end

    local wareSet = {}
    for _, w in ipairs(products)   do wareSet[w] = true end
    for _, w in ipairs(tradewares) do wareSet[w] = true end
    for w in pairs(cargo)          do wareSet[w] = true end

    for ware in pairs(wareSet) do
        if type(ware) == "string" then
            local name, transport, volume, icon
            pcall(function()
                name, transport, volume, icon = GetWareData(ware, "name", "transport", "volume", "icon")
            end)
            volume    = volume or 1; if volume <= 0 then volume = 1 end
            transport = transport or "container"
            local stock = tonumber(cargo[ware]) or 0
            local limit = 0
            if type(GetWareProductionLimit) == "function" then
                pcall(function() limit = tonumber(GetWareProductionLimit(station64, ware)) or 0 end)
            end
            arr[#arr + 1] = {
                id        = ware,
                name      = name or ware,
                icon      = (icon and icon ~= "") and icon or "solid",
                transport = transport,
                volume    = volume,
                stock     = stock,
                limit     = limit,
                stockM3   = stock * volume,
                limitM3   = limit * volume,
                stockPct  = (limit > 0) and (stock / limit * 100) or 0,
            }
        end
    end
    table.sort(arr, function(a, b) return (a.name or "") < (b.name or "") end)
    return arr
end

-- *** Transaktions-Log (Gewinn/Verlust) ***
--
-- Die FFI-Symbole TransactionLogEntry / GetNumTransactionLog /
-- GetTransactionLog deklariert der Spielkern (ego_detailmonitorhelper) — wir
-- deklarieren sie BEWUSST NICHT neu (eine Re-Deklaration eines benannten
-- struct/Funktion wuerde bei umgekehrter Ladereihenfolge den Kern-cdef-Block
-- sprengen). Stattdessen rufen wir sie defensiv per pcall auf; fehlen sie,
-- liefern die Reader leere Daten (Feature degradiert, kein Absturz).

-- Frachttyp einer Ware (memoisiert).
local wareTransportCache = {}
local function wareTransport(ware)
    if not ware or ware == "" then return "container" end
    local cached = wareTransportCache[ware]
    if cached ~= nil then return cached end
    local tr = "container"
    pcall(function() tr = GetWareData(ware, "transport") or "container" end)
    if tr == nil or tr == "" then tr = "container" end
    wareTransportCache[ware] = tr
    return tr
end

-- Ware-Anzeigename (memoisiert).
local wareNameCache = {}
local function wareName(ware)
    local cached = wareNameCache[ware]
    if cached ~= nil then return cached end
    local nm = ware
    pcall(function() nm = GetWareData(ware, "name") or ware end)
    wareNameCache[ware] = nm
    return nm
end

-- Ist die Komponente spielereigen? (zum Aussortieren interner DC<->DC-Trades).
local function isPlayerOwned(id64)
    if not id64 or id64 == 0 then return false end
    local owner
    local ok = pcall(function() owner = GetComponentData(id64, "owner") end)
    return ok and owner == "player"
end

--- Liest das Transaktions-Log einer Komponente (Station ODER Schiff) fuer das
--- Zeitfenster [jetzt-windowSec, jetzt]. Liefert eine flache Liste schlanker
--- Eintraege { eventtype, money(Cr), ware, amount, buyer, seller, partner }.
local function readTransactionLog(id64, windowSec)
    local out = {}
    if not id64 or id64 == 0 then return out end
    pcall(function()
        local endtime   = C.GetCurrentGameTime()
        local starttime = math.max(0, endtime - (windowSec or 3600))
        local num = tonumber(C.GetNumTransactionLog(id64, starttime, endtime)) or 0
        if num <= 0 then return end
        local buf = ffi.new("TransactionLogEntry[?]", num)
        num = tonumber(C.GetTransactionLog(buf, num, id64, starttime, endtime)) or 0
        for i = 0, num - 1 do
            out[#out + 1] = {
                eventtype = ffi.string(buf[i].eventtype),
                money     = tonumber(buf[i].money) / 100,
                ware      = ffi.string(buf[i].ware),
                amount    = tonumber(buf[i].amount) or 0,
                buyer     = tonumber(buf[i].buyerid)  or 0,
                seller    = tonumber(buf[i].sellerid) or 0,
                partner   = tonumber(buf[i].partnerid) or 0,
            }
        end
    end)
    return out
end

--- Netto-Bestandsaenderung je Ware aus dem Transaktions-Log im Zeitfenster:
--- eingekaufte (Station = Kaeufer -> +) minus verkaufte (Station = Verkaeufer
--- -> -) Einheiten. Zaehlt ALLE waren-tragenden Buchungen — also nicht nur
--- direkte Trades der Station ("trade"), sondern auch die Handelsauftrags-
--- Transfers der zugewiesenen Sammler/Verteiler ("orderqueue_add"/
--- "orderqueue_remove"), bei denen die Station Kaeufer bzw. Verkaeufer ist.
--- Reine Geld-Transfers (ware == "") werden ignoriert.
--- ACHTUNG: erfasst NUR Handel/Transfers, NICHT Produktion/Verbrauch (die
--- stehen nicht im Transaktions-Log). Liefert { [wareId] = netUnits }.
local function stockDeltaByWare(station64, windowSec)
    local delta = {}
    if not station64 or station64 == 0 then return delta end
    -- TEMP-DIAGNOSE (entfernen wenn Delta-Spalte verifiziert): zaehlt rohe
    -- Log-Eintraege vs. zugeordnete (buyer/seller == Station), um zu klaeren ob
    -- (a) das Transaktions-Log leer ist (interne Trades nicht erfasst) oder
    -- (b) der ID-Abgleich fehlschlaegt. Siehe Log-Tag [DN][nov].
    local rawN, matchN, wareN = 0, 0, 0
    local sampleBuyer, sampleSeller = nil, nil
    for _, e in ipairs(readTransactionLog(station64, windowSec)) do
        rawN = rawN + 1
        if sampleBuyer == nil and e.ware ~= "" then
            sampleBuyer, sampleSeller = e.buyer, e.seller
        end
        if e.ware ~= "" and e.amount ~= 0 then
            wareN = wareN + 1
            if e.buyer == station64 then
                matchN = matchN + 1
                delta[e.ware] = (delta[e.ware] or 0) + e.amount
            elseif e.seller == station64 then
                matchN = matchN + 1
                delta[e.ware] = (delta[e.ware] or 0) - e.amount
            end
        end
    end
    log(string.format(
        "Delta-Diag Station=%.0f win=%ds: roh=%d waren-eintraege=%d zugeordnet=%d | station64=%.0f sampleBuyer=%s sampleSeller=%s",
        station64, windowSec or 0, rawN, wareN, matchN, station64,
        tostring(sampleBuyer), tostring(sampleSeller)))
    return delta
end

-- Akkumulator fuer Gewinn/Verlust.
local function newPLAcc()
    return { total = 0, perType = {}, perWare = {} }
end

local function plAccAdd(acc, ware, amount, money)
    acc.total = acc.total + money
    local tr = wareTransport(ware)
    acc.perType[tr] = (acc.perType[tr] or 0) + money
    local w = acc.perWare[ware]
    if not w then w = { amount = 0, money = 0 }; acc.perWare[ware] = w end
    w.amount = w.amount + amount
    w.money  = w.money  + money
end

--- Verarbeitet Log-Eintraege in den Akkumulator. Nur echte Waren-Trades
--- ("trade"). externalOnly=true sortiert interne (spielereigene Gegenpartei)
--- Trades aus -> nur externe NPC-Trades zaehlen (containerId = das Objekt,
--- dessen Log gelesen wurde).
local function plConsume(acc, entries, containerId, externalOnly)
    for _, e in ipairs(entries) do
        if e.eventtype == "trade" and e.ware ~= "" then
            local include = true
            if externalOnly then
                local counter = (e.buyer ~= 0 and e.buyer ~= containerId) and e.buyer
                    or ((e.seller ~= 0 and e.seller ~= containerId) and e.seller)
                    or e.partner
                if isPlayerOwned(counter) then include = false end
            end
            if include then plAccAdd(acc, e.ware, e.amount, e.money) end
        end
    end
end

--- Schliesst einen Akkumulator ab: ALLE gehandelten Waren (nach Menge sortiert)
--- + Gesamtsumme. Kein Frachttyp-Breakdown mehr.
local function finalizePL(acc)
    local wares = {}
    for ware, w in pairs(acc.perWare) do
        wares[#wares + 1] = { id = ware, name = wareName(ware), amount = w.amount, money = w.money }
    end
    table.sort(wares, function(a, b)
        if a.amount ~= b.amount then return a.amount > b.amount end
        return (a.name or "") < (b.name or "")
    end)
    return { total = acc.total, wares = wares, numWares = #wares }
end

--- Liefert die Liste der Ueberschuss-Haendler-Schiffe (Rolle 'sell'), die einer
--- DC-Station unterstellt sind (rekursiv). Fuer das per-Station-Haendler-P/L.
local function collectStationSellShips(dcLuaId, roleById)
    local out = {}
    if not dcLuaId then return out end
    local subs
    local ok = pcall(function() subs = GetSubordinates(dcLuaId, nil, true) end)
    if not ok or type(subs) ~= "table" then return out end
    for _, sub in ipairs(subs) do
        local id = 0
        pcall(function() id = tonumber(ConvertIDTo64Bit(sub)) or 0 end)
        if id == 0 then id = toID64(sub) end
        if roleById[id] == "sell" then out[#out + 1] = id end
    end
    return out
end

--- Liefert die EINZELNEN, einer DC-Station als DN-Schiff zugewiesenen Schiffe
--- (rekursiv ueber GetSubordinates). Rollenbasiert (sell/transport) statt ueber
--- den variablen X4-Untergruppennamen (Alpha/Beta/Gamma...) -> robust gegen
--- wechselnde Gruppenbezeichnungen. Liefert sortierte Liste
--- { luaId, id64, role } (role = 'sell'|'transport').
local function collectStationTraderShips(dcLuaId, roleById)
    local out = {}
    if not dcLuaId then return out end
    local subs
    local ok = pcall(function() subs = GetSubordinates(dcLuaId, nil, true) end)
    if not ok or type(subs) ~= "table" then return out end
    for _, sub in ipairs(subs) do
        local id64 = 0
        pcall(function() id64 = tonumber(ConvertIDTo64Bit(sub)) or 0 end)
        if id64 == 0 then id64 = toID64(sub) end
        local role = roleById[id64]
        if role == "sell" or role == "transport" then
            out[#out + 1] = { luaId = sub, id64 = id64, role = role }
        end
    end
    table.sort(out, function(a, b)
        if a.role ~= b.role then return a.role == "sell" end  -- Haendler zuerst
        return tostring(a.luaId) < tostring(b.luaId)
    end)
    return out
end

--- Aggregiert das Gewinn/Verlust ueber eine Liste von Schiffen (Ueberschuss-
--- Haendler). Zaehlt alle Trades dieser Schiffe (deren Job per Definition NPC-
--- Handel ist). Liefert finalizePL-Ergebnis + ships = Anzahl Schiffe mit Log.
local function aggregateShipsPL(idList, windowSec)
    local acc   = newPLAcc()
    local ships = 0
    for _, id in ipairs(idList) do
        local entries = readTransactionLog(id, windowSec)
        if #entries > 0 then
            plConsume(acc, entries, id, false)
            ships = ships + 1
        end
    end
    local pl = finalizePL(acc)
    pl.ships = ships
    return pl
end

-- *** Datensammlung (gecacht) ***

local function buildData()
    local dcs       = getDCList()
    local roles     = getShipRoles()

    -- Pro DC: Name/Sektor + Frachttyp-Belegung.
    local dcEntries = {}
    for _, dc in ipairs(dcs) do
        local luaId = ConvertStringToLuaID(tostring(dc))
        local name, sector = "?", ""
        pcall(function() name, sector = GetComponentData(luaId, "name", "sector") end)
        dcEntries[#dcEntries + 1] = {
            id64   = dc,
            luaId  = luaId,
            name   = name or "?",
            sector = sector or "",
            types  = collectTransportTypes(dc),
        }
    end
    table.sort(dcEntries, function(a, b) return (a.name or "") < (b.name or "") end)

    local transportAgg, transportN = aggregateTransportTypes(roles.transport)
    local sellAgg,      sellN      = aggregateTransportTypes(roles.sell)

    -- Gewinn/Verlust der Ueberschuss-Haendler (per-Schiff-Transaktionslog).
    local windowSec = PL_WINDOWS[dno.plWindow] or 3600
    local sellPL    = aggregateShipsPL(roles.sell, windowSec)

    return {
        dcs          = dcEntries,
        transportAgg = transportAgg,
        transportN   = transportN,
        sellAgg      = sellAgg,
        sellN        = sellN,
        sellPL       = sellPL,
        roleById     = roles.byId or {},
        idleSet      = roles.idleSet or {},
    }
end

local function listHash()
    local parts = {}
    for _, id in ipairs(getDCList()) do parts[#parts + 1] = "d" .. tostring(id) end
    local roles = getShipRoles()
    parts[#parts + 1] = "t" .. tostring(#roles.transport)
    parts[#parts + 1] = "s" .. tostring(#roles.sell)
    parts[#parts + 1] = "w" .. tostring(dno.plWindow)  -- Zeitfenster -> Neuberechnung der P/L
    return table.concat(parts, ",")
end

local function getData()
    local hash = listHash()
    if dno.dataCache == nil
        or dno.dataCache.hash ~= hash
        or dno.dataCache.turnCounter >= dno.dataRefreshInterval then
        dno.dataCache = { turnCounter = 1, hash = hash, data = buildData() }
    else
        dno.dataCache.turnCounter = dno.dataCache.turnCounter + 1
    end
    return dno.dataCache.data
end

-- *** Tab-Registrierung ***

function dno.setupTab()
    local menu = dno.menuMap
    if menu == nil then log("setupTab: menu nil"); return end
    local cfg = dno.menuMapConfig
    local categories = cfg and cfg.propertyCategories or nil
    if categories == nil then log("setupTab: keine propertyCategories"); return end

    -- Hinter WOT bzw. PST bzw. "stations" einsortieren.
    local insertAfter, fallbackIdx = nil, nil
    for i, cat in ipairs(categories) do
        if cat.category == MODE then return end  -- schon registriert
        if cat.category == WOT_MODE or cat.category == PST_MODE then
            insertAfter = i
        elseif cat.category == "stations" and insertAfter == nil then
            insertAfter = i
        end
        if string.sub(cat.category, 1, 10) ~= "custom_tab" then
            fallbackIdx = i
        end
    end

    local idx = insertAfter or fallbackIdx
    if idx then
        table.insert(categories, idx + 1, {
            category = MODE,
            name     = "DN Netzwerk",
            icon     = TAB_ICON,
        })
        log("setupTab: Tab eingefuegt nach Index " .. tostring(idx))
    end
end

-- *** Vorbereitungs-Callback ***

--- Wird VOR dem Rendern aufgerufen. Beide Vorbild-Mods registrieren diesen
--- Callback; wir tun es ebenfalls (mode-guard), um exakt dem bewaehrten
--- kuertee-Pattern zu folgen. Phase 1 sammelt seine Daten selbst (getData),
--- daher hier nur ein harmloser No-Op mit Guard.
function dno.prepareTabData(infoTableData)
    if infoTableData == nil then return end
    if dno.menuMap == nil or dno.menuMap.propertyMode ~= MODE then return end
end

-- *** Render-Callback ***

function dno.displayTabData(numDisplayed, instance, ftable, infoTableData)
    if dno.menuMap == nil then return { numdisplayed = numDisplayed } end
    if dno.menuMap.propertyMode ~= MODE then return { numdisplayed = numDisplayed } end
    if infoTableData == nil then return { numdisplayed = numDisplayed } end

    local maxIcons = infoTableData.maxIcons or 5
    local totalCols = 5 + maxIcons
    local data = getData()
    local menu = dno.menuMap

    -- Haupt-Section-Header
    local headerRow = ftable:addRow(false, Helper.headerRowProperties)
    headerRow[1]:setColSpan(totalCols)
                :createText("DN \226\128\147 Netzwerk-\195\156bersicht", Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    -- Plain table (kein RowGroup): funktioniert auf X4 8.x und 9.x identisch.
    local tblOrGroup = ftable
    local WIDE = 1 + maxIcons   -- Spannweite fuer den breiten rechten Block (col5..)

    -- ── Zeitfenster-Auswahl fuer Gewinn/Verlust ──────────────────────────────
    do
        local selRow = tblOrGroup:addRow(true, { bgColor = Color["row_background"] })
        selRow[2]:createText("Gewinn/Verlust-Zeitfenster:")
        local cols = { 3, 4, 5 }
        for i, w in ipairs(PL_WINDOW_ORDER) do
            local c      = cols[i]
            local active = (dno.plWindow == w.key)
            local cell   = selRow[c]
            if c == 5 then cell:setColSpan(WIDE) end
            cell:createButton({ bgColor = active and Color["row_background_selected"] or Color["row_background_unselectable"] })
                :setText(w.label, {
                    halign = "center",
                    color  = active and (Color["text_positive"] or Color["text_normal"]) or Color["text_normal"],
                })
            cell.handlers.onClick = function()
                dno.plWindow = w.key
                menu.noupdate = true
                menu.refreshInfoFrame()
            end
        end
        numDisplayed = numDisplayed + 1
    end

    -- ── Helfer: aufklappbare Gewinn/Verlust-Zeile ──
    -- Zeigt eine Gesamt-Zeile (label + Summe) mit +/- Button. Aufgeklappt
    -- erscheinen darunter ALLE gehandelten Waren (Menge + P/L) — kein Top-5,
    -- kein Frachttyp-Breakdown. Gesamt steht immer oben.
    local function renderPLExpandable(label, pl, expanded, onToggle)
        local r = tblOrGroup:addRow(true, { bgColor = Color["row_background"] })
        r[1]:createButton():setText(expanded and "-" or "+", { halign = "center" })
        r[1].handlers.onClick = onToggle
        r[2]:createText(label)
        r[3]:setColSpan(totalCols - 2):createText(fmtMoney(pl.total or 0), { halign = "right" })
        numDisplayed = numDisplayed + 1

        if not expanded then return end

        local h = tblOrGroup:addRow(true, Helper.headerRowProperties)
        h[2]:createText("Ware", Helper.headerRowCenteredProperties)
        h[3]:createText("Menge", Helper.headerRowCenteredProperties)
        h[4]:setColSpan(totalCols - 3):createText("Gewinn/Verlust", Helper.headerRowCenteredProperties)
        numDisplayed = numDisplayed + 1

        local wares = pl.wares or {}
        if #wares == 0 then
            local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
            dr[2]:setColSpan(totalCols - 1):createText("Keine Transaktionen im Zeitfenster.")
            numDisplayed = numDisplayed + 1
        else
            for _, w in ipairs(wares) do
                local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                dr[2]:createText(w.name)
                dr[3]:createText(fmtInt(w.amount), { halign = "right" })
                dr[4]:setColSpan(totalCols - 3):createText(fmtMoney(w.money), { halign = "right" })
                numDisplayed = numDisplayed + 1
            end
        end
    end

    -- ── Abschnitt: DC-Stationen ──────────────────────────────────────────────
    local dcHdr = tblOrGroup:addRow(false, Helper.headerRowProperties)
    dcHdr[1]:setColSpan(totalCols)
            :createText("DC-Stationen (" .. tostring(#data.dcs) .. ")", Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    -- Spaltenkopf. WICHTIG zu den Spaltenbreiten der "Mein Besitz"-Tabelle
    -- (menu_map.xpl 8452-8459): col1 = Button-Breite, col2 = min 14% (flex),
    -- col3 = auto (flex), col4 = min 5% (waechst mit Inhalt), col5..col10 = feste
    -- schmale Icon-Breite. Lesbare Zahlen daher NUR in col2/3/4 + dem zusammen-
    -- gefassten Block col5..col10 (span 1+maxIcons) -> kein Abschneiden.
    -- (WIDE ist oben bereits definiert.)
    -- Rechts (col maxIcons+4, span 2) eine "Handel"-Spalte fuer den NetTrade-Link.
    local chRow = tblOrGroup:addRow(false, { fixed = true })
    chRow[2]:createText("Station", Helper.headerRowCenteredProperties)
    chRow[3]:createText(TRANSPORT_NAME.container, Helper.headerRowCenteredProperties)
    chRow[4]:createText(TRANSPORT_NAME.solid,     Helper.headerRowCenteredProperties)
    chRow[5]:setColSpan(WIDE - 2):createText(TRANSPORT_NAME.liquid, Helper.headerRowCenteredProperties)
    chRow[maxIcons + 4]:setColSpan(2):createText("Handel", Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    if #data.dcs == 0 then
        local r = tblOrGroup:addRow(false, { interactive = false })
        r[2]:setColSpan(totalCols - 1):createText("Keine DC-Stationen registriert.")
        numDisplayed = numDisplayed + 1
    else
        local menu = dno.menuMap
        for _, dc in ipairs(data.dcs) do
            -- Mouseover mit Kondensat (falls vorhanden) + absoluten m³-Werten.
            local moParts = {}
            for _, tr in ipairs(TRANSPORT_ORDER) do
                local info = dc.types[tr]
                if info and (info.capacity or 0) > 0 then
                    moParts[#moParts + 1] = (TRANSPORT_NAME[tr] or tr) .. ": "
                        .. fmtInt(info.spaceUsed) .. " / " .. fmtInt(info.capacity) .. CUBIC
                end
            end
            local mo = table.concat(moParts, "\n")

            -- Auswaehlbare Zeile im production_stations_tab-Stil:
            -- kanonische rowdata { "property", <luaId>, nil, 0 } -> menu_map kann
            -- Auswahl/Highlight korrekt verarbeiten (keine Phantasie-Tabelle!).
            local nm, col, bgCol, font
            pcall(function()
                nm, col, bgCol, font = menu.getContainerNameAndColors(dc.luaId, 0, true, false, true)
            end)
            nm = nm or dc.name or "?"

            local row = tblOrGroup:addRow({ "property", dc.luaId, nil, 0 }, {
                bgColor       = bgCol or Color["row_background"],
                multiSelected = menu.isSelectedComponent(dc.luaId),
            })
            if menu.isSelectedComponent(dc.luaId) then menu.setrow = row.index end
            pcall(function()
                if IsSameComponent(dc.luaId, menu.highlightedbordercomponent) then
                    menu.sethighlightborderrow = row.index
                end
            end)

            -- Spalte 1: Auf-/Zuklapp-Knopf
            local key      = tostring(dc.id64)
            local expanded = dno.expandedStations[key]
            row[1]:createButton({ scaling = false })
                  :setText(expanded and "-" or "+", { scaling = true, halign = "center" })
            row[1].handlers.onClick = function()
                dno.expandedStations[key] = not dno.expandedStations[key]
                menu.noupdate = true
                menu.refreshInfoFrame()
            end

            row[2]:createText(
                nm .. ((dc.sector ~= "" and dc.sector ~= nil) and ("\n" .. dc.sector) or ""),
                { color = col, font = font, mouseOverText = mo })

            -- +/- auf die volle Zeilenhoehe ziehen (wie production_stations_tab).
            local rowH = row[2]:getMinTextHeight(true)
            if row[1].type == "button" then row[1].properties.height = rowH end

            local function pctCell(c, tr, span)
                local info = dc.types[tr]
                local used = info and info.spaceUsed or 0
                local cap  = info and info.capacity  or 0
                local cell = row[c]
                if span then cell:setColSpan(span) end
                cell:createText(pctText(used, cap), { halign = "right", mouseOverText = mo })
            end
            pctCell(3, "container")
            pctCell(4, "solid")
            pctCell(5, "liquid", WIDE - 2)

            -- Spalte (maxIcons+4), span 2: Link -> oeffnet den "Netzwerk-Handel"-
            -- Tab DIESER Station direkt im rechten Info-Panel (analog
            -- production_stations_tab: infoSubmenuObject + infoMode.right setzen).
            local ntCell = row[maxIcons + 4]
            ntCell:setColSpan(2)
            local ntCellW   = ntCell:getWidth()
            local ntIconSz  = math.min(ntCellW, rowH)
            local ntIconX   = (ntCellW - ntIconSz) / 2
            local ntIconY   = (rowH    - ntIconSz) / 2
            ntCell:createButton({ mouseOverText = "Netzwerk-Handel dieser Station \195\182ffnen", scaling = false })
                  :setIcon(TAB_ICON, { scaling = false, width = ntIconSz, height = ntIconSz, x = ntIconX, y = ntIconY })
            ntCell.handlers.onClick = function()
                local obj64 = ConvertIDTo64Bit(dc.luaId)
                menu.infoSubmenuObject = obj64
                menu.infoMode["right"] = "dn_network_trade"
                if menu.searchTableMode == "info" then
                    menu.refreshInfoFrame2()
                else
                    menu.buttonToggleRightBar("info")
                end
            end
            ntCell.properties.height = rowH
            numDisplayed = numDisplayed + 1

            -- ── Aufgeklappt: zwei aufklappbare Unter-Abschnitte (PST-Stil) ──
            if expanded then
                -- Unter-Abschnitt 1: Belegung nach Frachttyp
                local fExp = dno.expandedFracht[key]
                local fRow = tblOrGroup:addRow(true, {})
                fRow[1]:createButton():setText(fExp and "-" or "+", { halign = "center" })
                fRow[1].handlers.onClick = function()
                    dno.expandedFracht[key] = not dno.expandedFracht[key]
                    menu.noupdate = true
                    menu.refreshInfoFrame()
                end
                fRow[2]:setColSpan(totalCols - 1):createText("Belegung nach Frachttyp")
                numDisplayed = numDisplayed + 1

                if fExp then
                    local dh = tblOrGroup:addRow(true, Helper.headerRowProperties)
                    dh[2]:createText("Frachttyp", Helper.headerRowCenteredProperties)
                    dh[3]:createText("Belegt",    Helper.headerRowCenteredProperties)
                    dh[4]:createText("Kapazit\195\164t", Helper.headerRowCenteredProperties)
                    dh[5]:setColSpan(WIDE):createText("%", Helper.headerRowCenteredProperties)
                    numDisplayed = numDisplayed + 1

                    local anyType = false
                    for _, tr in ipairs(TRANSPORT_ORDER) do
                        local info = dc.types[tr]
                        if info and (info.capacity or 0) > 0 then
                            anyType = true
                            local used, cap = info.spaceUsed or 0, info.capacity or 0
                            local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                            dr[2]:createText(TRANSPORT_NAME[tr] or tr)
                            dr[3]:createText(fmtInt(used) .. CUBIC, { halign = "right" })
                            dr[4]:createText(fmtInt(cap)  .. CUBIC, { halign = "right" })
                            dr[5]:setColSpan(WIDE):createText(pctText(used, cap), { halign = "right" })
                            numDisplayed = numDisplayed + 1
                        end
                    end
                    if not anyType then
                        local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                        dr[2]:setColSpan(totalCols - 1):createText("Keine Frachtkapazit\195\164t.")
                        numDisplayed = numDisplayed + 1
                    end
                end

                -- Unter-Abschnitt 2: Waren (pro-Ware-Statistik, on-demand)
                local wExp = dno.expandedWaren[key]
                local wRow = tblOrGroup:addRow(true, {})
                wRow[1]:createButton():setText(wExp and "-" or "+", { halign = "center" })
                wRow[1].handlers.onClick = function()
                    dno.expandedWaren[key] = not dno.expandedWaren[key]
                    menu.noupdate = true
                    menu.refreshInfoFrame()
                end
                wRow[2]:setColSpan(totalCols - 1):createText("Waren")
                numDisplayed = numDisplayed + 1

                if wExp then
                    local wares = collectStationWares(dc.id64)
                    -- Bestandsaenderung (Handels-Netto) je Ware im aktuellen Fenster.
                    local windowSec = PL_WINDOWS[dno.plWindow] or 3600
                    local delta     = stockDeltaByWare(dc.id64, windowSec)
                    local wh = tblOrGroup:addRow(true, Helper.headerRowProperties)
                    wh[2]:createText("Ware",    Helper.headerRowCenteredProperties)
                    wh[3]:createText("Bestand", Helper.headerRowCenteredProperties)
                    wh[4]:createText("\206\148 " .. windowLabel(), Helper.headerRowCenteredProperties)
                    wh[5]:setColSpan(WIDE):createText("Limit / Belegung", Helper.headerRowCenteredProperties)
                    numDisplayed = numDisplayed + 1

                    if #wares == 0 then
                        local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                        dr[2]:setColSpan(totalCols - 1):createText("Keine Waren.")
                        numDisplayed = numDisplayed + 1
                    else
                        local iconSize = (type(menu.getShipIconWidth) == "function") and menu.getShipIconWidth() or nil
                        for _, w in ipairs(wares) do
                            local wmo = fmtInt(w.stockM3) .. " / " .. fmtInt(w.limitM3) .. CUBIC
                            local dr  = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                            if iconSize then
                                dr[2]:createIcon(w.icon, { scaling = false, width = iconSize, height = iconSize, mouseOverText = wmo })
                                     :setText(w.name, { x = iconSize + Helper.standardTextOffsetx, mouseOverText = wmo })
                            else
                                dr[2]:createText(w.name, { mouseOverText = wmo })
                            end
                            dr[3]:createText(fmtInt(w.stock), { halign = "right", mouseOverText = wmo })
                            dr[4]:createText(fmtDelta(delta[w.id] or 0), {
                                halign = "right",
                                mouseOverText = "Netto-Bestandsaenderung im Zeitfenster (Einkauf - Verkauf).\nUmfasst direkte Stations-Trades UND die Handelsauftraege\nder zugewiesenen Sammler/Verteiler.\nOhne Produktion/Verbrauch.",
                            })
                            local limStr = (w.limit > 0 and fmtInt(w.limit) or "--") .. "   " .. pctText(w.stock, w.limit)
                            dr[5]:setColSpan(WIDE):createText(limStr, { halign = "right", mouseOverText = wmo })
                            numDisplayed = numDisplayed + 1
                        end
                    end
                end

                -- Unter-Abschnitt 3: Transporter (Rolle x Frachttyp, on-demand)
                local sExp = dno.expandedShips[key]
                local sRow = tblOrGroup:addRow(true, {})
                sRow[1]:createButton():setText(sExp and "-" or "+", { halign = "center" })
                sRow[1].handlers.onClick = function()
                    dno.expandedShips[key] = not dno.expandedShips[key]
                    menu.noupdate = true
                    menu.refreshInfoFrame()
                end
                sRow[2]:setColSpan(totalCols - 1):createText("Transporter")
                numDisplayed = numDisplayed + 1

                if sExp then
                    local counts = collectStationShips(dc.luaId, data.roleById, data.idleSet)
                    local sh = tblOrGroup:addRow(true, Helper.headerRowProperties)
                    sh[2]:createText("Rolle (Gesamt)", Helper.headerRowCenteredProperties)
                    sh[3]:createText(TRANSPORT_NAME.container, Helper.headerRowCenteredProperties)
                    sh[4]:createText(TRANSPORT_NAME.solid,     Helper.headerRowCenteredProperties)
                    sh[5]:setColSpan(WIDE):createText(TRANSPORT_NAME.liquid, Helper.headerRowCenteredProperties)
                    numDisplayed = numDisplayed + 1

                    -- Pro Frachttyp-Spalte: "Anzahl (untaetig)".
                    local function shipRow(label, bucket)
                        local idleT = bucket.idleByType or {}
                        local function cell(n, idle)
                            return tostring(n or 0) .. " (" .. tostring(idle or 0) .. ")"
                        end
                        local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                        dr[2]:createText(label .. " (" .. tostring(bucket.total or 0) .. ")")
                        dr[3]:createText(cell(bucket.container, idleT.container), { halign = "right" })
                        dr[4]:createText(cell(bucket.solid,     idleT.solid),     { halign = "right" })
                        -- Fluessig + Kondensat in den breiten Block.
                        local liq     = (bucket.liquid or 0) + (bucket.condensate or 0)
                        local liqIdle = (idleT.liquid or 0) + (idleT.condensate or 0)
                        dr[5]:setColSpan(WIDE):createText(cell(liq, liqIdle), { halign = "right" })
                        numDisplayed = numDisplayed + 1
                    end
                    shipRow("Sammler / Verteiler", counts.transport)
                    shipRow("\195\156berschuss-H\195\164ndler", counts.sell)
                end

                -- Unter-Abschnitt 4: Gewinn/Verlust (Transaktions-Log, on-demand).
                -- Aufgeklappt: zwei eigenstaendig aufklappbare Gesamt-Zeilen —
                --   * "NPC-Handel"        : nur externe NPC-Trades DIESER Station
                --                           (interne DC<->DC-Umverteilung gefiltert).
                --   * "Ueberschuss-Haendler": nur die Haendler-Schiffe (Rolle 'sell')
                --                           DIESER Station, aus deren Transaktionslog.
                local plExp = dno.expandedStationPL[key]
                local plRow = tblOrGroup:addRow(true, {})
                plRow[1]:createButton():setText(plExp and "-" or "+", { halign = "center" })
                plRow[1].handlers.onClick = function()
                    dno.expandedStationPL[key] = not dno.expandedStationPL[key]
                    menu.noupdate = true
                    menu.refreshInfoFrame()
                end
                plRow[2]:setColSpan(totalCols - 1):createText("Gewinn/Verlust")
                numDisplayed = numDisplayed + 1

                if plExp then
                    local windowSec = PL_WINDOWS[dno.plWindow] or 3600

                    -- NPC-Handel der Station (externe Trades).
                    local npcAcc = newPLAcc()
                    plConsume(npcAcc, readTransactionLog(dc.id64, windowSec), dc.id64, true)
                    renderPLExpandable("NPC-Handel", finalizePL(npcAcc),
                        dno.expandedStationPLnpc[key], function()
                            dno.expandedStationPLnpc[key] = not dno.expandedStationPLnpc[key]
                            menu.noupdate = true
                            menu.refreshInfoFrame()
                        end)

                    -- Ueberschuss-Haendler dieser Station (Rolle 'sell').
                    local sellShips = collectStationSellShips(dc.luaId, data.roleById)
                    renderPLExpandable("\195\156berschuss-H\195\164ndler",
                        aggregateShipsPL(sellShips, windowSec),
                        dno.expandedStationPLtrader[key], function()
                            dno.expandedStationPLtrader[key] = not dno.expandedStationPLtrader[key]
                            menu.noupdate = true
                            menu.refreshInfoFrame()
                        end)
                end

                -- Unter-Abschnitt 5: Zugewiesene Haendler (Einzelschiffe, anklickbar).
                -- Listet die der Station zugewiesenen DN-Schiffe namentlich auf —
                -- rollenbasiert ermittelt, daher unabhaengig vom (wechselnden)
                -- X4-Untergruppennamen (Alpha/Beta/Gamma...). Jede Zeile ist eine
                -- auswaehlbare Property-Zeile (Klick -> Schiff selektieren).
                local trExp    = dno.expandedTraders[key]
                local trRow     = tblOrGroup:addRow(true, {})
                trRow[1]:createButton():setText(trExp and "-" or "+", { halign = "center" })
                trRow[1].handlers.onClick = function()
                    dno.expandedTraders[key] = not dno.expandedTraders[key]
                    menu.noupdate = true
                    menu.refreshInfoFrame()
                end
                trRow[2]:setColSpan(totalCols - 1):createText("Zugewiesene H\195\164ndler")
                numDisplayed = numDisplayed + 1

                if trExp then
                    -- GetSubordinates (rekursiv) nur on-demand wie die uebrigen
                    -- Unter-Sektionen.
                    local traders = collectStationTraderShips(dc.luaId, data.roleById)
                    if #traders == 0 then
                        local dr = tblOrGroup:addRow(true, { bgColor = Color["row_background_unselectable"] })
                        dr[2]:setColSpan(totalCols - 1):createText("Keine zugewiesenen Schiffe.")
                        numDisplayed = numDisplayed + 1
                    else
                        for _, sh in ipairs(traders) do
                            local snm, scol, sbg, sfont
                            pcall(function()
                                snm, scol, sbg, sfont =
                                    menu.getContainerNameAndColors(sh.luaId, 0, true, false, true)
                            end)
                            snm = snm or "?"
                            local roleLabel = (sh.role == "sell")
                                and "\195\156berschuss-H\195\164ndler" or "Sammler / Verteiler"
                            local dr = tblOrGroup:addRow({ "property", sh.luaId, nil, 0 }, {
                                bgColor       = sbg or Color["row_background_unselectable"],
                                multiSelected = menu.isSelectedComponent(sh.luaId),
                            })
                            if menu.isSelectedComponent(sh.luaId) then menu.setrow = dr.index end
                            pcall(function()
                                if IsSameComponent(sh.luaId, menu.highlightedbordercomponent) then
                                    menu.sethighlightborderrow = dr.index
                                end
                            end)
                            dr[2]:setColSpan(3):createText(snm, { color = scol, font = sfont })
                            dr[5]:setColSpan(WIDE):createText(roleLabel, { halign = "right" })
                            numDisplayed = numDisplayed + 1
                        end
                    end
                end
            end
        end
    end

    -- ── Helfer: aggregierter Abschnitt (Sammler/Verteiler bzw. Ueberschuss) ──
    local function renderAggSection(title, agg, count)
        local hdr = tblOrGroup:addRow(false, Helper.headerRowProperties)
        hdr[1]:setColSpan(totalCols)
              :createText(title .. " (" .. tostring(count) .. " Schiffe)", Helper.headerRowCenteredProperties)
        numDisplayed = numDisplayed + 1

        local any = false
        for _, tr in ipairs(TRANSPORT_ORDER) do
            local info = agg[tr]
            if info and (info.capacity or 0) > 0 then
                any = true
                local r = tblOrGroup:addRow(false, { bgColor = Color["row_background"] })
                -- Label nur col2; langer m\194\179-Wert ueber cols 3..ende (breiter
                -- Flex-Bereich col3/col4 + Block), sonst wird er abgeschnitten.
                r[2]:createText(TRANSPORT_NAME[tr] or tr)
                r[3]:setColSpan(totalCols - 2):createText(fillText(info.spaceUsed, info.capacity), { halign = "right" })
                numDisplayed = numDisplayed + 1
            end
        end
        if not any then
            local r = tblOrGroup:addRow(false, { interactive = false })
            r[2]:setColSpan(totalCols - 1):createText("Keine Schiffe mit Cargo.")
            numDisplayed = numDisplayed + 1
        end
    end

    renderAggSection("Sammler / Verteiler (aggregiert)", data.transportAgg, data.transportN)
    renderAggSection("\195\156berschuss-H\195\164ndler (aggregiert)", data.sellAgg, data.sellN)

    -- ── Abschnitt: Ueberschuss-Haendler – Gewinn/Verlust (aggregiert) ──
    -- Aus dem Transaktions-Log der Haendler-Schiffe selbst (Rolle 'sell').
    -- Gesamt steht oben mit '+' zum Aufklappen -> Gewinn pro gehandelter Ware.
    do
        local pl  = data.sellPL or { wares = {}, total = 0, ships = 0 }
        local hdr = tblOrGroup:addRow(false, Helper.headerRowProperties)
        hdr[1]:setColSpan(totalCols):createText(
            "\195\156berschuss-H\195\164ndler \226\128\147 Gewinn/Verlust (" .. tostring(pl.ships or 0) .. " Schiffe)",
            Helper.headerRowCenteredProperties)
        numDisplayed = numDisplayed + 1
        renderPLExpandable("Gesamt", pl, dno.expandedSellPL, function()
            dno.expandedSellPL = not dno.expandedSellPL
            menu.noupdate = true
            menu.refreshInfoFrame()
        end)
    end

    return { numdisplayed = numDisplayed }
end

-- *** Init ***

function dno.Init(menuMap)
    dno.menuMap       = menuMap
    dno.menuMapConfig = menuMap.uix_getConfig()
    pcall(function() dno.playerId = ConvertStringTo64Bit(tostring(C.GetPlayerID())) end)

    menuMap.registerCallback(
        "createPropertyOwned_on_add_other_objects_infoTableData",
        dno.prepareTabData)
    menuMap.registerCallback(
        "createPropertyOwned_on_createPropertySection_unassignedships",
        dno.displayTabData)

    dno.setupTab()
    log("Init fertig, playerId=" .. tostring(dno.playerId))
end

local function Init()
    local menuMap = Helper.getMenu("MapMenu")
    if menuMap == nil or type(menuMap.registerCallback) ~= "function" then
        log("Init: MapMenu/kuertee UI Extensions nicht verfuegbar")
        return
    end
    dno.Init(menuMap)
end

Register_OnLoad_Init(Init)
