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
-- PHASE 2 (spaeter): Gewinn/Verlust-Statistiken (Transaktions-Log,
--   Zeitfenster Stunde/Tag/Woche).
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
local TAB_ICON = "mapst_fs_trade"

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

-- Belegungs-String "12.345 / 50.000 m\195\179 (25%)" inkl. Farbcode nach Fuellgrad.
local CUBIC = " m\195\179"  -- " m³"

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
--- Liefert { transport = { id64, ... }, sell = { id64, ... } }.
local function getShipRoles()
    local out = { transport = {}, sell = {} }
    if not dno.playerId then return out end
    local saved = GetNPCBlackboard(dno.playerId, "$dn_saved_ship_roles")
    if type(saved) ~= "table" then return out end
    for i = 1, #saved do
        local e = saved[i]
        if type(e) == "table" then
            local shipv = e.ship or e["$ship"]
            local role  = e.role or e["$role"]
            local id = toID64(shipv)
            if id and id ~= 0 then
                if role == "transport" then
                    out.transport[#out.transport + 1] = id
                elseif role == "sell" then
                    out.sell[#out.sell + 1] = id
                end
            end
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

    return {
        dcs          = dcEntries,
        transportAgg = transportAgg,
        transportN   = transportN,
        sellAgg      = sellAgg,
        sellN        = sellN,
    }
end

local function listHash()
    local parts = {}
    for _, id in ipairs(getDCList()) do parts[#parts + 1] = "d" .. tostring(id) end
    local roles = getShipRoles()
    parts[#parts + 1] = "t" .. tostring(#roles.transport)
    parts[#parts + 1] = "s" .. tostring(#roles.sell)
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

    -- Haupt-Section-Header
    local headerRow = ftable:addRow(false, Helper.headerRowProperties)
    headerRow[1]:setColSpan(totalCols)
                :createText("DN \226\128\147 Netzwerk-\195\156bersicht", Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    -- Plain table (kein RowGroup): funktioniert auf X4 8.x und 9.x identisch.
    local tblOrGroup = ftable

    -- ── Abschnitt: DC-Stationen ──────────────────────────────────────────────
    local dcHdr = tblOrGroup:addRow(false, Helper.headerRowProperties)
    dcHdr[1]:setColSpan(totalCols)
            :createText("DC-Stationen (" .. tostring(#data.dcs) .. ")", Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    -- Spaltenkopf: Station | Container | Fest | Fluessig
    local chRow = tblOrGroup:addRow(false, { fixed = true })
    chRow[2]:setColSpan(3):createText("Station", Helper.headerRowCenteredProperties)
    chRow[5]:setColSpan(2):createText(TRANSPORT_NAME.container, Helper.headerRowCenteredProperties)
    chRow[7]:setColSpan(2):createText(TRANSPORT_NAME.solid,     Helper.headerRowCenteredProperties)
    chRow[9]:setColSpan(2):createText(TRANSPORT_NAME.liquid,    Helper.headerRowCenteredProperties)
    numDisplayed = numDisplayed + 1

    if #data.dcs == 0 then
        local r = tblOrGroup:addRow(false, { interactive = false })
        r[2]:setColSpan(totalCols - 1):createText("Keine DC-Stationen registriert.")
        numDisplayed = numDisplayed + 1
    else
        for _, dc in ipairs(data.dcs) do
            -- WICHTIG: rowdata = false + interactive = false.
            -- Eine Tabellen-rowdata wie { "dcrow", id } wuerde von menu_map als
            -- { typ, komponente, ... } interpretiert; beim (Auto-)Anklicken indiziert
            -- der onClick-Handler dann einen nil-Wert -> "Mein Besitz" oeffnet nicht mehr.
            local row = tblOrGroup:addRow(false, { bgColor = Color["row_background"], interactive = false })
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

            row[2]:setColSpan(3):createText(
                (dc.name or "?") .. "\n" .. (dc.sector or ""),
                { mouseOverText = mo })

            local function cell(col, tr)
                local info = dc.types[tr]
                local used = info and info.spaceUsed or 0
                local cap  = info and info.capacity  or 0
                row[col]:setColSpan(2):createText(pctText(used, cap), { halign = "right", mouseOverText = mo })
            end
            cell(5, "container")
            cell(7, "solid")
            cell(9, "liquid")
            numDisplayed = numDisplayed + 1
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
                r[2]:setColSpan(3):createText(TRANSPORT_NAME[tr] or tr)
                r[5]:setColSpan(totalCols - 4):createText(fillText(info.spaceUsed, info.capacity), { halign = "right" })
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
