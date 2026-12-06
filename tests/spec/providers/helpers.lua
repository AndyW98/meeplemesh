-- Shared fixtures for provider specs (mocked; no network, no TTS).
local M = {}

-- Built at runtime so no key-shaped literal is ever committed
-- (scripts/check-forbidden-files.sh scans for them).
M.KEY = "sk-" .. "test" .. string.rep("Q7", 20)
M.HEADER_SECRET = "hdr" .. string.rep("X4", 12)

function M.config(overrides)
    local c = { base_url = "https://api.example.invalid/v1", model = "test-model", api_key = M.KEY }
    for k, v in pairs(overrides or {}) do c[k] = v end
    return c
end

function M.chat_reply(content, extra)
    local message = { role = "assistant", content = content }
    local body = {
        id = "chatcmpl-1", object = "chat.completion", model = "served-model",
        choices = { { index = 0, message = message, finish_reason = "stop" } },
        usage = { prompt_tokens = 5, completion_tokens = 1, total_tokens = 6 },
    }
    for k, v in pairs(extra or {}) do message[k] = v end
    return { status = 200, json = body }
end

function M.tool_reply(arguments, name)
    local body = {
        model = "served-model",
        choices = { {
            index = 0,
            finish_reason = "tool_calls",
            message = {
                role = "assistant",
                tool_calls = { { id = "call_1", type = "function",
                    ["function"] = { name = name or "submit_action", arguments = arguments } } },
            },
        } },
    }
    return { status = 200, json = body }
end

M.ACTION_SCHEMA = {
    type = "object",
    properties = {
        action = { type = "string", enum = { "move", "pass" } },
        target = { type = "integer", minimum = 1, maximum = 9 },
        say = { type = "string", maxLength = 80 },
    },
    required = { "action" },
    additionalProperties = false,
}

--- Collect every string the user could see from a TTS stub env.
function M.visible_output(env)
    local parts = {}
    for _, s in ipairs(env.printed) do parts[#parts + 1] = s end
    for _, l in ipairs(env.logged) do parts[#parts + 1] = tostring(l.value) .. tostring(l.label) end
    for _, b in ipairs(env.broadcast) do parts[#parts + 1] = tostring(b.message) end
    return table.concat(parts, "\n")
end

--- Deep-serialise any Lua value (including functions' upvalues are NOT
-- reachable; only table contents) for "does the key appear anywhere" checks.
function M.dump(value, seen)
    seen = seen or {}
    if type(value) ~= "table" then return tostring(value) end
    if seen[value] then return "" end
    seen[value] = true
    local parts = {}
    for k, v in pairs(value) do parts[#parts + 1] = M.dump(k, seen) .. "=" .. M.dump(v, seen) end
    return "{" .. table.concat(parts, ",") .. "}"
end

return M
