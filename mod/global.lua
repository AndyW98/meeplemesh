-- mod/global.lua: entry point of the MeepleMesh Global script.
--
-- The build bundles this file and every module it requires into
-- build/mod/global.lua, which is what TTS loads (audit D1). Keep this file
-- thin: it wires TTS events to SDK modules. Game-specific wiring belongs in
-- an adapter entry, not here.

local version = require("sdk.version")

-- TTS event handler (global by design; declared in .luacheckrc).
-- script_state is "" on a fresh game (audit SP-4). Nothing is restored yet;
-- settings persistence arrives with #4 (audit D13).
function onLoad(script_state) -- luacheck: ignore 212
    -- print() goes to the host's chat only (audit UI-8); log() may be public
    -- (UI-9), so it is not used for anything sensitive.
    print("[MeepleMesh] " .. version.describe() .. " loaded")
end
