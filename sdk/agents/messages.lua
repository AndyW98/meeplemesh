-- sdk/agents/messages.lua: friendly host-facing text for an AI decision that
-- waits for the host (issue #12). Game-independent; pure Lua, no TTS globals.
--
--   local messages = require("sdk.agents.messages")
--   messages.awaiting("Red", "auth") -- "Red's AI move needs you: ..."
--
-- Texts never contain keys, URLs, model output or another seat's data: they
-- are built only from the seat name and a fixed reason code, and each says
-- what to do next. Each fits the host panel line (MAX_LENGTH).

local M = {}

M.MAX_LENGTH = 160

M.TEXT = {
    auth = "the model service refused the API key. Check the key, then press Retry AI move.",
    invalid_config = "the model service rejected the request. Check the address and model name, then Retry AI move.",
    provider_failed = "the model service is not answering. Check it (or the Connector) is running, then Retry AI move.",
    rate_limited = "the model service is busy (rate limited). Wait a minute or pick another model, then Retry AI move.",
    timeout_exhausted = "the model did not answer in time. Press Retry AI move, or set a longer timeout.",
    invalid_exhausted = "the model kept choosing moves that are not allowed. Press Retry AI move, or make the move.",
}
M.DEFAULT = "something went wrong while asking the model. Press Retry AI move, or make the move yourself."

-- Seconds a request may run before the "AI thinking" line says what it may be
-- waiting for (#105): TTS holds a request to a new address until the host
-- answers its network prompt, and the Lua API cannot tell (audit WR-22).
M.THINKING_NOTICE_S = 10

--- "AI thinking" line for `seat` whose request has run `waited_s` seconds.
-- `endpoint` ("host:port", optional) is the address TTS may be asking about.
function M.thinking(seat, waited_s, endpoint)
    local who = type(seat) == "string" and seat:match("^[%w_%-]+$") and seat or "an AI seat"
    if type(waited_s) ~= "number" or waited_s < M.THINKING_NOTICE_S then
        return "AI thinking (" .. who .. ")."
    end
    local where = type(endpoint) == "string" and endpoint:match("^[%w%.%-]+:%d+$") and endpoint or "the model's address"
    local text = "AI thinking (" .. who .. ") for " .. math.floor(waited_s) .. " s. No answer yet: if TTS asks for "
        .. "network access (shield icon, bottom left), allow " .. where .. "."
    if #text > M.MAX_LENGTH then text = text:sub(1, M.MAX_LENGTH) end
    return text
end

--- Text for a decision of `seat` waiting for the host because of `reason`.
function M.awaiting(seat, reason)
    local who = type(seat) == "string" and seat:match("^[%w_%-]+$") and (seat .. "'s AI move") or "An AI move"
    local text = who .. " needs you: " .. (M.TEXT[reason] or M.DEFAULT)
    if #text > M.MAX_LENGTH then text = text:sub(1, M.MAX_LENGTH) end
    return text
end

return M
