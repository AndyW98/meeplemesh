-- sdk/updates/workshop.lua: Steam Workshop source for update checks (#33).
--
-- OFF BY DEFAULT and UNVERIFIED (audit D16). No Workshop metadata endpoint
-- that works without a key has been confirmed from a primary source or in a
-- real WebRequest call, and MeepleMesh has no published item yet, so
-- PUBLISHED_ITEM_ID is empty. This module therefore only defines:
--   * the enabled rule (a numeric item id must be configured),
--   * the interface a fetcher must satisfy, and
--   * how a remote result is compared (semver vs timestamp-only).
-- It never performs a request itself. The checker calls a fetcher only if
-- one is injected AND an item id is set.
--
-- Fetcher interface: fetch(item_id, callback) where callback receives
--   { version = "1.2.3"|nil, updated_at = <epoch seconds>|nil, url = "..."|nil }
-- or { error = "reason" }.
--
-- Lua 5.2 / MoonSharp only.

local version = require("sdk.version")

local M = {}

M.SOURCE = "workshop"
M.PUBLISHED_ITEM_ID = "" -- empty until the owner publishes manually
M.ENDPOINT_VERIFIED = false

--- True if `item_id` is a usable Workshop item id (digits only).
function M.enabled(item_id)
    return type(item_id) == "string" and item_id:match("^%d+$") ~= nil
end

--- Workshop page link for an item id (shown as copyable text), or nil.
function M.link(item_id)
    if not M.enabled(item_id) then return nil end
    return "https://steamcommunity.com/sharedfiles/filedetails/?id=" .. item_id
end

--- Compare the installed build with a remote Workshop result.
-- installed = { version = "x.y.z", published_at = <epoch>|nil }
-- remote    = result table from a fetcher.
-- Returns { kind = "semver"|"timestamp", newer = bool, equal = bool } or
-- nil, reason. "timestamp" means only "something changed since your copy
-- was published"; it says nothing about version numbers.
function M.compare(installed, remote)
    if type(installed) ~= "table" or type(remote) ~= "table" then
        return nil, "bad input"
    end
    if type(remote.version) == "string" and version.parse(remote.version) then
        local c = version.compare(remote.version, installed.version)
        if c then return { kind = "semver", newer = c == 1, equal = c == 0 } end
    end
    local theirs, ours = tonumber(remote.updated_at), tonumber(installed.published_at)
    if theirs and ours then
        return { kind = "timestamp", newer = theirs > ours, equal = theirs == ours }
    end
    return nil, "no comparable version or timestamp"
end

return M
