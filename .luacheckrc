-- luacheck configuration for MeepleMesh.
--
-- Shipped Lua (sdk/, adapters/, mod/) is checked against the library subset
-- TTS actually loads (MoonSharp, Lua 5.2 based; audit LUA-1..LUA-5, D1, D2)
-- plus the TTS API globals. Any other global, read or write, is an error, so
-- typos and forbidden libraries (io, load, dofile, debug, os.execute...) fail
-- `make lint`.

-- Lua 5.2 libraries TTS documents as loaded (audit LUA-2). Deliberately
-- absent: io, package, debug, load, loadfile, dofile, loadstring, module,
-- and every os function except the four time functions (LUA-3..LUA-5).
stds.moonsharp_tts = {
    read_globals = {
        -- Basic, ErrorHandling, Metatables, TableIterators, GlobalConsts
        "assert", "collectgarbage", "error", "print", "select", "type",
        "tonumber", "tostring", "unpack",
        "pcall", "xpcall",
        "getmetatable", "setmetatable", "rawequal", "rawget", "rawlen", "rawset",
        "next", "ipairs", "pairs",
        "_G", "_VERSION", "_MOONSHARP",
        -- Libraries
        "bit32", "coroutine", "math", "string", "table", "dynamic",
        os = { fields = { "clock", "date", "difftime", "time" } },
        -- Provided by the bundle prelude (tools/build/bundle.py), not by TTS.
        -- Only string-literal module names are allowed; the bundler rejects
        -- anything else at build time.
        "require",
    },
}

-- TTS API globals (https://api.tabletopsimulator.com/, see the audit).
-- Read-only: scripts call them but must never replace them.
stds.tts_api = {
    read_globals = {
        -- Base functions
        "addContextMenuItem", "addHotkey", "broadcastToAll", "broadcastToColor",
        "clearContextMenu", "clearPixelPaint", "clearVectorPaint", "copy",
        "destroyObject", "flipTable", "getAllObjects", "getObjectFromGUID",
        "getObjects", "getObjectsWithAllTags", "getObjectsWithAnyTags",
        "getObjectsWithTag", "getSeatedPlayers", "group", "log", "logStyle",
        "paste", "printToAll", "printToColor", "sendExternalMessage",
        "showHotkeyConfig", "spawnObject", "spawnObjectData", "spawnObjectJSON",
        "startLuaCoroutine", "stringColorToRGB", "getNotes", "setNotes",
        -- Global classes and managers
        "Backgrounds", "Color", "Global", "Grid", "Hands", "Info", "JSON",
        "Lighting", "MusicPlayer", "Notes", "Physics", "Player", "Tables",
        "Time", "Turns", "UI", "Vector", "Wait", "WebRequest",
        -- Object script context
        "self",
    },
}

-- TTS event handlers. Entry scripts define them as globals; nothing else may.
stds.tts_events = {
    globals = {
        "onLoad", "onSave", "onUpdate", "onFixedUpdate", "onChat",
        "onExternalMessage", "onScriptingButtonDown", "onScriptingButtonUp",
        "onPlayerChangeColor", "onPlayerConnect", "onPlayerDisconnect",
        "onPlayerTurn", "onPlayerTurnEnd", "onPlayerTurnStart",
        "onObjectSpawn", "onObjectDestroy", "onObjectDrop", "onObjectPickUp",
        "onObjectEnterContainer", "onObjectLeaveContainer", "onObjectEnterZone",
        "onObjectLeaveZone", "onObjectRandomize", "onObjectRotate",
        "onObjectFlick", "onObjectHover", "onObjectNumberTyped",
        "onObjectSearchStart", "onObjectSearchEnd", "onObjectStateChange",
        "onObjectTriggerEffect", "onObjectPeek", "onBlindfold", "onPlayerPing",
    },
}

std = "moonsharp_tts+tts_api"
max_line_length = 120
codes = true

files["mod/"] = { std = "moonsharp_tts+tts_api+tts_events" }

-- Unit tests run on reference Lua 5.2 with busted, outside TTS.
files["tests/"] = { std = "lua52+busted+tts_api", max_line_length = 140 }
files["tests/stubs/"] = { std = "lua52+tts_api", globals = { "print" } }

-- In-game probes from #1 are throwaway scripts with their own conventions.
exclude_files = { "tools/probes/", "build/", "dist/", ".luarocks/", "lua_modules/", "node_modules/" }
