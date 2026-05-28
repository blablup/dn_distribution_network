-- ============================================================
-- Distribution Network – dn_options_shim.lua
--
-- Kompatibilitaets-Shim fuer SMAPI (sn_mod_support_apis) Custom-
-- Options-Menues unter X4 9.x.
--
-- PROBLEM
-- Das X4-9.x Options-Menue (hier via kuertees gameoptions.xpl) ruft in
-- menu.onSelectElement (Zeile ~14126):
--     local option = menu.rowDataMap[uitable][row]
-- OHNE Nil-Guard. Alle ~30 anderen Fundstellen nutzen die Form
--     menu.rowDataMap[uitable] and menu.rowDataMap[uitable][row]
--
-- SMAPI baut sein Custom-Options-Menue ueber einen displayOptions-Override
-- und fuellt menu.rowDataMap NICHT (im SMAPI-Code stehen dazu nur TODOs).
-- Fuer SMAPI-Tabellen ist daher menu.rowDataMap[uitable] == nil -> JEDER
-- Klick crasht mit "attempt to index a nil value", BEVOR der jeweilige
-- Button-/Select-Callback laeuft. Damit ist die Navigation in unserem
-- ESC-Optionsmenue (und in jedem anderen SMAPI-Optionsmenue) tot.
--
-- Da keine SMAPI-Version mit Fix existiert, wickeln wir
-- OptionsMenu.onSelectElement defensiv um: fehlt rowDataMap[uitable], legen
-- wir eine leere Tabelle an. Dann liefert Zeile 14126 nil statt zu crashen,
-- der restliche if/elseif-Block (currentOption-Cases) no-opt sauber, und
-- SMAPIs eigenes Callback-Routing (onButtonConfirmed/onSelectElement ->
-- DN_Menu_Button_Confirm / DN_Menu_OnSelect) greift wie vorgesehen.
--
-- Der Eingriff ist rein defensiv (es wird nur eine fehlende leere Tabelle
-- ergaenzt) und damit auch fuer alle anderen Mods unschaedlich.
-- ============================================================

local function log(msg)
    if type(DebugError) == "function" then
        DebugError("[DN][lua][optshim] " .. tostring(msg))
    end
end

local function patchOptionsMenu()
    if type(Helper) ~= "table" or type(Helper.getMenu) ~= "function" then
        return
    end
    local menu = Helper.getMenu("OptionsMenu")
    if not menu then
        return
    end
    if menu.dn_rowdatamap_guard then
        return -- bereits gepatcht
    end
    local orig = menu.onSelectElement
    if type(orig) ~= "function" then
        log("OptionsMenu.onSelectElement ist keine Funktion - Shim nicht angewendet")
        return
    end

    menu.onSelectElement = function(uitable, ...)
        -- SMAPI-Custom-Menues registrieren ihre Tabelle nicht in rowDataMap.
        -- Leere Tabelle anlegen verhindert den ungeschuetzten Nil-Index.
        if menu.rowDataMap == nil then menu.rowDataMap = {} end
        if uitable ~= nil and menu.rowDataMap[uitable] == nil then
            menu.rowDataMap[uitable] = {}
        end
        return orig(uitable, ...)
    end

    menu.dn_rowdatamap_guard = true
    log("rowDataMap-Guard auf OptionsMenu.onSelectElement angewendet")
end

-- Direkt versuchen (falls Menue + Helper schon bereit sind) ...
patchOptionsMenu()

-- ... und zusaetzlich beim naechsten Menue-Load/Reload erneut anwenden,
-- damit der Guard auch nach einem Lua-Reload sicher sitzt.
if type(Register_OnLoad_Init) == "function" then
    Register_OnLoad_Init(patchOptionsMenu, "extensions.dn_distribution_network.ui.dn_options_shim")
end
