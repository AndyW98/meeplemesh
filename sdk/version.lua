-- sdk/version.lua: installed MeepleMesh version and release channel.
--
-- The values are NOT written here by hand. The build (tools/build/bundle.py)
-- generates the module "sdk.build_info" with the version and channel passed
-- on its command line (for releases, semantic-release's next version) and
-- bundles it next to this file. When the source runs unbundled (unit tests),
-- that module does not exist and the development defaults below apply.
--
-- Lua 5.2 / MoonSharp only (audit D2): no 5.3+ features, no lambda syntax.

local M = {}

M.PRODUCT = "MeepleMesh"
M.DEV_VERSION = "0.0.0-dev"
M.DEV_CHANNEL = "dev"
M.CHANNELS = { dev = true, beta = true, stable = true }

local function load_build_info()
    local ok, info = pcall(require, "sdk.build_info")
    if ok and type(info) == "table" and type(info.version) == "string"
        and type(info.channel) == "string" then
        return info.version, info.channel
    end
    return M.DEV_VERSION, M.DEV_CHANNEL
end

local installed_version, installed_channel = load_build_info()

--- Installed version string, e.g. "1.2.3" or "0.0.0-dev".
function M.version()
    return installed_version
end

--- Installed release channel: "dev", "beta" or "stable".
function M.channel()
    return installed_channel
end

--- Human-readable label, e.g. "MeepleMesh 1.2.3 (stable)".
function M.describe()
    return M.PRODUCT .. " " .. installed_version .. " (" .. installed_channel .. ")"
end

--- Parse a semantic version ("1.2.3", "v1.2.3-beta.1", "1.2.3+build").
-- Returns a table {major, minor, patch, prerelease = {...}} or nil, reason.
function M.parse(text)
    if type(text) ~= "string" then
        return nil, "version must be a string"
    end
    local core, rest = text:match("^v?(%d+%.%d+%.%d+)(.*)$")
    if not core then
        return nil, "not a semantic version: " .. text
    end
    local major, minor, patch = core:match("^(%d+)%.(%d+)%.(%d+)$")
    rest = rest:gsub("%+[0-9A-Za-z%.%-]+$", "") -- build metadata is ignored
    local prerelease = {}
    if rest ~= "" then
        local pre = rest:match("^%-([0-9A-Za-z%.%-]+)$")
        if not pre then
            return nil, "not a semantic version: " .. text
        end
        for ident in pre:gmatch("[^%.]+") do
            prerelease[#prerelease + 1] = tonumber(ident:match("^%d+$") or "") or ident
        end
    end
    return {
        major = tonumber(major),
        minor = tonumber(minor),
        patch = tonumber(patch),
        prerelease = prerelease,
    }
end

local function compare_identifiers(a, b)
    local ta, tb = type(a), type(b)
    if ta == tb then
        if a == b then return 0 end
        return a < b and -1 or 1
    end
    -- Numeric identifiers sort before alphanumeric ones (semver 11.4.3).
    return ta == "number" and -1 or 1
end

--- Compare two version strings by semver precedence.
-- Returns -1, 0 or 1, or nil, reason if either does not parse.
function M.compare(a, b)
    local va, err_a = M.parse(a)
    if not va then return nil, err_a end
    local vb, err_b = M.parse(b)
    if not vb then return nil, err_b end
    for _, key in ipairs({ "major", "minor", "patch" }) do
        if va[key] ~= vb[key] then
            return va[key] < vb[key] and -1 or 1
        end
    end
    local pa, pb = va.prerelease, vb.prerelease
    if #pa == 0 and #pb == 0 then return 0 end
    if #pa == 0 then return 1 end -- a release outranks its prereleases
    if #pb == 0 then return -1 end
    for i = 1, math.max(#pa, #pb) do
        if pa[i] == nil then return -1 end
        if pb[i] == nil then return 1 end
        local c = compare_identifiers(pa[i], pb[i])
        if c ~= 0 then return c end
    end
    return 0
end

return M
