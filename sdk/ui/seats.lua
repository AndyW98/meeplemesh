-- sdk/ui/seats.lua: which seats exist and who sits in them (issue #4).
--
-- Pure Lua, no TTS globals. The glue in mod/global.lua passes in the seated
-- players (from TTS Player.getPlayers()); an adapter may pass its own seat
-- list instead of the TTS colours.
--
-- Rule that keeps assignments safe: assignments are keyed by seat (colour),
-- never by player, and joining, leaving or switching colour only updates
-- occupancy. An assignment is never rewritten automatically; a conflict (a
-- player sitting at an AI seat) is reported by validation and blocks start
-- until the host resolves it.

local host_config = require("sdk.ui.host_config")

local M = {}

--- The ten TTS player colours that can hold a seat, in TTS's colour order.
-- Grey (spectators) and Black (game master) are not seats.
M.DEFAULT_SEATS = {
    "White", "Brown", "Red", "Orange", "Yellow",
    "Green", "Teal", "Blue", "Purple", "Pink",
}

M.NON_SEAT_COLORS = { Grey = true, Black = true }

--- Check an adapter-provided seat list. Returns a clean copy or nil, message.
-- Names must be unique, non-empty strings; `allowed` (optional) restricts
-- them, e.g. to the colours the panel XML has rows for.
function M.normalize_seat_list(list, allowed)
    if list == nil then
        local copy = {}
        for i, name in ipairs(M.DEFAULT_SEATS) do copy[i] = name end
        return copy
    end
    if type(list) ~= "table" or #list == 0 then
        return nil, "seat list must be a non-empty list"
    end
    local seen, copy = {}, {}
    for i, name in ipairs(list) do
        if type(name) ~= "string" or name == "" then
            return nil, "seat " .. i .. " has no name"
        end
        if seen[name] then
            return nil, "seat " .. name .. " is listed twice"
        end
        if M.NON_SEAT_COLORS[name] then
            return nil, name .. " can't be a seat (spectator or game master colour)"
        end
        if allowed then
            local ok = false
            for _, a in ipairs(allowed) do
                if a == name then ok = true end
            end
            if not ok then return nil, "seat " .. name .. " is not supported by the panel" end
        end
        seen[name] = true
        copy[#copy + 1] = name
    end
    return copy
end

--- Occupancy from a list of players ({color=..., name=...}): seat -> name.
-- Players in non-seat colours or seats not in `seat_list` are ignored.
-- `exclude` (optional) is a colour to treat as empty (a player who is
-- disconnecting but may still be listed).
function M.occupancy(players, seat_list, exclude)
    local in_list = {}
    for _, name in ipairs(seat_list) do in_list[name] = true end
    local occupied = {}
    for _, p in ipairs(players or {}) do
        if type(p) == "table" and in_list[p.color] and p.color ~= exclude then
            occupied[p.color] = (type(p.name) == "string" and p.name ~= "") and p.name or p.color
        end
    end
    return occupied
end

--- Make sure every listed seat has an assignment. New seats become Human if
-- a player sits there, otherwise Empty. Existing assignments are kept as
-- they are; assignments for seats not in the list are kept too (an adapter
-- may change the list; they come back unchanged). Returns the seat names
-- that were added.
function M.ensure(config, seat_list, occupied)
    config.seats = config.seats or {}
    local added = {}
    for _, name in ipairs(seat_list) do
        if config.seats[name] == nil then
            config.seats[name] = host_config.default_seat(occupied and occupied[name] and "human" or "empty")
            added[#added + 1] = name
        end
    end
    return added
end

--- Info line for a seat: who sits there and any conflict. Returns text, level
-- ("ok", "warning" or "error").
function M.describe(seat, occupant)
    if not seat then return "", "ok" end
    if seat.kind == "ai" then
        if occupant then
            return "Conflict: " .. occupant .. " is sitting at this AI seat", "error"
        end
        return "AI", "ok"
    elseif seat.kind == "human" then
        if occupant then return "Seated: " .. occupant, "ok" end
        return "Waiting for a player", "warning"
    end
    if occupant then
        return "Seated: " .. occupant .. " (seat marked Empty)", "warning"
    end
    return "", "ok"
end

return M
