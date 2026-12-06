-- sdk/board/suppress.lua: ignore object events caused by our own moves (issue #7).
--
--   local suppress_mod = require("sdk.board.suppress")
--   local guard = assert(suppress_mod.new({ clock = my_clock }))  -- seconds
--   guard:mark(guid)                -- "a script is moving this object now"
--   guard:is_suppressed(guid)       -- true while the event window is open
--   guard:clear(guid)               -- drop the mark early
--   guard:run(guid, fn)             -- mark, run fn (pcall), keep the mark
--
-- The TTS API audit does not say whether object events fire when a SCRIPT
-- moves an object (EVT-15, unverified), and smooth moves have no completion
-- callback, only isSmoothMoving polling (OBJ-13) - see
-- docs/developer/tts-api-audit.md section 11. So instead of trying to tell
-- scripted events from human ones, the board marks the objects it is moving
-- and ignores their events during a time window.
--
-- Pure data with one injected dependency: options.clock is a function
-- returning seconds as a number (never read from TTS), so tests advance time
-- by hand. options.window is the base window in seconds (> 0, <= 60,
-- default 1.0). A mark lives until clock() + window + extra_seconds.
--
-- Pure Lua 5.2 / MoonSharp safe: no library beyond string/math/type/assert.

local M = {}

M.DEFAULT_WINDOW = 1.0
M.MAX_WINDOW = 60

local function valid_guid(s)
    return type(s) == "string" and #s >= 1 and #s <= 32
        and string.find(s, "^[%w]+$") ~= nil
end

-- NaN-safe range check: NaN fails every comparison, so `not (lo <= n <= hi)`
-- rejects it.
local function in_range(n, lo, hi)
    return type(n) == "number" and n >= lo and n <= hi
end

local Guard = {}
Guard.__index = Guard

--- New guard. options: clock (REQUIRED function returning seconds), window
-- (number > 0 and <= 60, default 1.0). Returns (guard) or (nil, reason).
function M.new(options)
    options = options or {}
    if type(options.clock) ~= "function" then return nil, "clock must be a function" end
    local window = options.window or M.DEFAULT_WINDOW
    if not in_range(window, 0, M.MAX_WINDOW) or window <= 0 then
        return nil, "bad window"
    end
    return setmetatable({
        clock = options.clock,
        window = window,
        marks = {},
    }, Guard)
end

--- Mark a guid as moved-by-script until clock() + window + extra_seconds.
-- extra_seconds (optional) must be a number in [0, 60]. If already marked,
-- the LATER expiry wins (a re-mark never shortens the window). Returns true
-- or (nil, "bad guid") / (nil, "bad duration").
function Guard:mark(guid, extra_seconds)
    if not valid_guid(guid) then return nil, "bad guid" end
    if extra_seconds ~= nil and not in_range(extra_seconds, 0, M.MAX_WINDOW) then
        return nil, "bad duration"
    end
    local expiry = self.clock() + self.window + (extra_seconds or 0)
    local current = self.marks[guid]
    if current and current > expiry then return true end
    self.marks[guid] = expiry
    return true
end

--- True while the guid is marked and the window has not passed. Expired
-- entries are removed when checked.
function Guard:is_suppressed(guid)
    local expiry = self.marks[guid]
    if not expiry then return false end
    if self.clock() < expiry then return true end
    self.marks[guid] = nil
    return false
end

--- Drop a mark. Never errors when the guid is absent.
function Guard:clear(guid)
    self.marks[guid] = nil
end

--- Number of guids currently suppressed (expired entries are dropped first).
function Guard:active()
    local now = self.clock()
    local n = 0
    for guid, expiry in pairs(self.marks) do
        if now < expiry then
            n = n + 1
        else
            self.marks[guid] = nil -- clearing a live key during pairs is safe
        end
    end
    return n
end

--- Mark the guid, then call fn() protected, and return pcall's results
-- (true, ... or false, err). The mark STAYS after fn returns: the object
-- event it caused may arrive later (and may never arrive, EVT-15). If the
-- mark itself is rejected (bad guid / bad duration), fn is NOT called and
-- the rejection (nil, reason) is returned instead.
function Guard:run(guid, fn, extra_seconds)
    local ok, reason = self:mark(guid, extra_seconds)
    if not ok then return nil, reason end
    return pcall(fn)
end

return M
