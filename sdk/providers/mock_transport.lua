-- MOCK: scripted transport for tests and offline demos. Never talks to a network.
--
-- Implements the transport interface of sdk/providers/webrequest_transport.lua.
-- Replies are scripted in order with queue(); each send() takes the next one.
--
--   local mock = require("sdk.providers.mock_transport").new()
--   mock:queue({ status = 200, json = { choices = { ... } } })
--   mock:queue({ error = "connection refused" })            -- network failure
--   mock:queue({ status = 429, retry_after = 2 })            -- HTTP error
--   mock:queue({ status = 200, body = "not json", delay = 3 }) -- late reply
--   mock:queue({ status = 200, json = {...}, duplicate = true }) -- delivered twice
--   mock:queue({ hold = true })                               -- test calls mock:deliver(i, reply)
--   mock:queue({ status = 200, json = {...}, ignore_cancel = true, delay = 5 })
--   providers.set_transport(mock)
--
-- Reply fields: status (default 200), body (string) or json (table, encoded
-- with sdk/providers/codec.lua), error (transport failure string),
-- retry_after (seconds), delay (seconds via TTS Wait.time; nil = deliver
-- synchronously inside send()), duplicate (deliver twice), hold (never
-- deliver on its own), ignore_cancel (deliver even after cancel(), like a
-- WebRequest whose dispose() did not stop the callback, audit WR-11).
-- With no reply queued, send() delivers { error = "mock: no scripted reply" }.
--
-- Recorded requests (mock.requests) are REDACTED copies safe to show users:
-- sensitive header values are replaced, and `has_authorization` says whether
-- an Authorization header was sent. The raw key is never stored by the mock.

local codec = require("sdk.providers.codec")
local errors = require("sdk.providers.errors")

local M = { MOCK = true }

local Mock = {}
Mock.__index = Mock

--- New mock transport. `options.default` is the reply used when the queue is empty.
function M.new(options)
    options = options or {}
    local mock = setmetatable({ replies = {}, requests = {}, handles = {}, default = options.default }, Mock)
    -- Allow transport.send(request, cb) (no colon), matching the interface.
    mock.send = function(request, on_response) return Mock.send_request(mock, request, on_response) end
    return mock
end

--- Append scripted replies (each argument is one reply table).
function Mock:queue(...)
    for i = 1, select("#", ...) do self.replies[#self.replies + 1] = (select(i, ...)) end
    return self
end

local function redacted_copy(request)
    local headers, secrets, has_auth = {}, {}, false
    for k, v in pairs(request.headers or {}) do
        if errors.is_sensitive_header(k) then
            secrets[#secrets + 1] = tostring(v)
            headers[k] = "[REDACTED]"
            if string.lower(k) == "authorization" then has_auth = true end
        else
            headers[k] = v
        end
    end
    return {
        url = errors.redact(request.url, secrets),
        method = request.method,
        headers = headers,
        body = request.body and errors.redact(request.body, secrets) or nil,
        has_authorization = has_auth,
    }
end

local function to_response(reply)
    if reply.error then return { error = reply.error, status = 0 } end
    local body = reply.body
    if body == nil and reply.json ~= nil then body = assert(codec.encode(reply.json)) end
    return { status = reply.status or 200, body = body, retry_after = reply.retry_after }
end

function Mock.send_request(self, request, on_response)
    local index = #self.requests + 1
    self.requests[index] = redacted_copy(request)
    local reply = table.remove(self.replies, 1) or self.default or { error = "mock: no scripted reply" }
    local handle = { index = index, cancelled = false, delivered = 0 }
    self.handles[index] = handle

    local function deliver(override)
        if handle.cancelled and not reply.ignore_cancel and not override then return end
        handle.delivered = handle.delivered + 1
        on_response(to_response(override or reply))
    end
    handle.deliver = deliver

    function handle.cancel()
        local was = not handle.cancelled
        handle.cancelled = true
        return was
    end

    if not reply.hold then
        local times = reply.duplicate and 2 or 1
        for _ = 1, times do
            if reply.delay then
                Wait.time(function() deliver() end, reply.delay)
            else
                deliver()
            end
        end
    end
    return handle
end

--- Deliver a reply to held request number `index` (or re-deliver: late or
-- duplicate responses). Ignores cancellation, like a real late callback.
function Mock:deliver(index, reply)
    local handle = assert(self.handles[index], "no mock request #" .. tostring(index))
    handle.deliver(reply or { status = 200, body = "" })
end

--- Number of requests sent so far.
function Mock:count()
    return #self.requests
end

return M
