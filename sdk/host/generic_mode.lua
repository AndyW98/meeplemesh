-- sdk/host/generic_mode.lua: the "generic" game mode for an existing mod (issue #66).
--
--   local generic_mode = require("sdk.host.generic_mode")
--   runtime.new({ mode = generic_mode.new(), ... })
--   generic_mode.new({ api = fake_table_api })     -- tests: a fake table (tests/fixtures/fake_table.lua)
--
-- The controller object's default mode: no game-specific code, no rules,
-- no board. Seats are the TTS player colours; each AI seat's agent observes
-- the live table through the sandbox adapter (sdk/sandbox/adapter.lua:
-- observe(seat) is the seat's privacy-filtered view, issues #14/#15). The
-- existing mod stays the source of truth for the table (#64).
--
-- Limits of this step (the next #16 package wires them):
--   * apply() is the sandbox stub: it returns false, "not implemented", so a
--     model's action is handed to the human path (the queue's awaiting state)
--     instead of changing the table;
--   * whose turn it is: set_active_seat(seat) queues one decision for that
--     seat when it is an AI seat; there is no panel control for it yet, so
--     in practice no decision is queued until #16 adds the controls;
--   * object events are not turned into proposals; onObjectStateChange only
--     keeps the sandbox handles bound to the new GUID.
--
-- Saves only the sandbox handles (no names of private objects; see
-- sdk/sandbox/adapter.lua serialize) under the section "sandbox".

local sandbox = require("sdk.sandbox.adapter")
local reader = require("sdk.sandbox.reader")
local revision_mod = require("sdk.state.revision")
local seats = require("sdk.ui.seats")

local M = {}

M.NAME = "generic"

-- Placeholder action schema until #16 defines the generic physical actions:
-- the model says what it wants to do in words; the host carries it out.
M.ACTION_SCHEMA = {
    type = "object",
    description = "Say what you want to do on your turn, in one or two sentences. A human at the table "
        .. "carries it out.",
    properties = {
        intent = { type = "string", minLength = 1, maxLength = 400,
            description = "What you want to do, naming objects by the handles in your view." },
    },
    required = { "intent" },
    additionalProperties = false,
}

M.SYSTEM_PROMPT = "You are an AI player at a Tabletop Simulator table, playing the seat named in your view. "
    .. "You see only what that seat may see. The people at the table know the rules; actions are not "
    .. "pre-checked and humans settle disputes. Answer only with the action tool."

M.TURN_INSTRUCTION = "It is your turn. Look at your view and say what you want to do."

--- New generic mode. options: api (sdk/sandbox/reader api; default the live
-- TTS table), seat_list (default the TTS colours), private_areas, labels
-- (passed to the sandbox adapter).
function M.new(options)
    options = options or {}
    local mode = { name = M.NAME }

    function mode.build(sections, _api)
        local active = nil
        local adapter = assert(sandbox.new({
            api = options.api or reader.live_api(),
            active_seat = function() return active end,
            private_areas = options.private_areas,
            labels = options.labels,
        }))
        if sections.sandbox ~= nil then
            adapter.restore(sections.sandbox) -- invalid data: start with fresh handles
        end
        local seat_list = {}
        for i, s in ipairs(options.seat_list or seats.DEFAULT_SEATS) do seat_list[i] = s end

        local g = {
            name = M.NAME,
            adapter = adapter,
            revision = revision_mod.new(),
        }

        function g.seat_list()
            local copy = {}
            for i, s in ipairs(seat_list) do copy[i] = s end
            return copy
        end

        function g.seat_config(seat)
            return { schema = M.ACTION_SCHEMA, system_prompt = M.SYSTEM_PROMPT, color = seat }
        end

        --- Host control (wired to the panel by #16): whose turn it is, or nil.
        function g.set_active_seat(seat)
            active = seat
            adapter.set_active_seat(seat)
        end

        function g.active_seat() return active end

        function g.pending()
            if active == nil then return {} end
            return { { seat = active, kind = "turn", instruction = M.TURN_INSTRUCTION } }
        end

        function g.serialize(out)
            out.sandbox = adapter.serialize()
        end

        function g.on_object_event(kind, _player_color, object, old_guid)
            if kind ~= "onObjectStateChange" or object == nil or type(old_guid) ~= "string" then return end
            local ok, guid = pcall(function() return object.getGUID() end)
            if ok and type(guid) == "string" then adapter.on_state_change(old_guid, guid) end
        end

        return g
    end

    return mode
end

return M
