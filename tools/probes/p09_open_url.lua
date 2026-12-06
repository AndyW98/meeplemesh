--[[
MeepleMesh probe P09: can a script send the host to a web page in the SYSTEM
browser? (issue #37, claims URL-1..URL-4 in tools/probes/README.md)

Why: the "Connect a model" setup guide (#37) must tell the host where to
download the MeepleMesh Connector. The TTS API docs (Berserk-Games/
Tabletop-Simulator-API @ 82e567b) document no function that opens a URL in the
system browser; the only browser they document is the in-game Tablet object
(`Browser.url`, `setValue` on a Tablet). So the guide shows the address as a
read-only text field the host copies. This probe checks:

  URL-1  no undocumented global that looks like "open URL" exists (names are
         listed, nothing is ever called);
  URL-2  whether a URL printed in chat is clickable and, if so, where it opens;
  URL-3  whether text in a readOnly XML InputField can be selected and copied
         with Ctrl+A / Ctrl+C (Cmd on a Mac) and pasted into the system browser;
  URL-4  (optional, TRY_TABLET = true) whether a Tablet object shows the page
         and whether downloads from it reach the computer (expected: no).

Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
The probe opens no connection itself; the page is the public MeepleMesh
release page. Nothing is typed or sent anywhere.

Steps:
  1. Read the [MM-PROBE P09] lines in chat (host only).
  2. Click the address printed in chat. Record: not clickable / opens Steam
     overlay / opens system browser / other.
  3. In the panel at the top of the screen, click the address field, press
     Ctrl+A then Ctrl+C, and paste into your system browser's address bar.
     Record: copied / could not select / could not copy. Try typing into it too
     (readOnly should refuse) and record.
  4. Optional: set TRY_TABLET = true, run again and record what the Tablet shows.
]]

local ID = "[MM-PROBE P09] "
local TARGET_URL = "https://github.com/AndyW98/meeplemesh/releases/latest"
local TRY_TABLET = false

local function report(msg)
    print(ID .. msg)
end

-- URL-1: list globals whose names suggest opening URLs. Never call them.
local function scan_globals()
    local hits = {}
    local words = { "url", "browser", "open", "overlay", "steam", "link", "web" }
    for name, value in pairs(_G) do
        if type(name) == "string" then
            local lower = string.lower(name)
            for _, w in ipairs(words) do
                if string.find(lower, w, 1, true) then
                    hits[#hits + 1] = name .. ":" .. type(value)
                    break
                end
            end
        end
    end
    table.sort(hits)
    report("URL-1 globals matching url/browser/open/overlay/steam/link/web: "
        .. (#hits > 0 and table.concat(hits, ", ") or "none"))
    -- Members of documented managers that might open pages (listed, not called).
    for _, manager in ipairs({ "WebRequest", "UI", "Player", "Notes" }) do
        local t = rawget(_G, manager)
        if type(t) == "table" then
            local names = {}
            for k in pairs(t) do
                if type(k) == "string" and (string.find(string.lower(k), "url", 1, true)
                    or string.find(string.lower(k), "open", 1, true)) then
                    names[#names + 1] = k
                end
            end
            table.sort(names)
            report("URL-1 " .. manager .. " members with url/open: "
                .. (#names > 0 and table.concat(names, ", ") or "none (or not enumerable)"))
        end
    end
end

-- URL-3: a read-only field holding the address.
local function show_field()
    UI.setXml([[
<Panel id="p09" rectAlignment="UpperCenter" offsetXY="0 -80" width="640" height="90" color="#1E1E1EF0">
  <VerticalLayout padding="8" spacing="4">
    <Text color="#FFFFFF" fontSize="13">P09: click the box, Ctrl+A, Ctrl+C, then paste into your browser</Text>
    <InputField id="p09_url" readOnly="true" fontSize="13">]] .. TARGET_URL .. [[</InputField>
  </VerticalLayout>
</Panel>]])
    report("URL-3 read-only field shown at the top of the screen; record whether copy works")
end

function onLoad()
    report("start; target " .. TARGET_URL)
    scan_globals()
    report("URL-2 click this address if it is a link: " .. TARGET_URL)
    show_field()
    if TRY_TABLET then
        spawnObject({
            type = "Tablet",
            position = { 0, 3, 0 },
            callback_function = function(obj)
                obj.Browser.url = TARGET_URL
                report("URL-4 tablet spawned with Browser.url set; record what it shows and whether downloads work")
            end,
        })
    else
        report("URL-4 skipped (TRY_TABLET = false)")
    end
    report("done; record results in tools/probes/README.md")
end
