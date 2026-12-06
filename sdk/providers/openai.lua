-- sdk/providers/openai.lua: OpenAI-compatible chat completions (request
-- building and response parsing). No I/O here; see sdk/providers.lua.
--
-- Request: POST <base_url>/chat/completions, JSON body, `stream = false`
-- (audit D8). With a schema, the schema is offered as a single function tool
-- and the model is asked to call it (tool_choice); with `tools = false` the
-- model is expected to answer with JSON text instead, which is extracted and
-- parsed. Either way the result is validated against the schema and returned
-- as plain data. Model output is never executed.

local codec = require("sdk.providers.codec")
local errors = require("sdk.providers.errors")
local schema = require("sdk.providers.schema")

local M = {}

M.DEFAULT_TOOL_NAME = "submit_action"

local VALID_ROLES = { system = true, user = true, assistant = true, tool = true }
-- Optional sampling parameters copied from opts into the request body.
local PASSTHROUGH = { "temperature", "top_p", "max_tokens", "seed", "stop" }

--- Join the base URL and an API path ("/chat/completions").
function M.endpoint(base_url, path)
    return (string.gsub(base_url, "/+$", "")) .. path
end

local function check_messages(messages)
    if type(messages) ~= "table" or #messages == 0 then return "messages must be a non-empty list" end
    for i, m in ipairs(messages) do
        if type(m) ~= "table" or not VALID_ROLES[m.role] then
            return "message " .. i .. " has no valid role"
        end
        if type(m.content) ~= "string" then
            return "message " .. i .. " content must be a string"
        end
    end
    return nil
end

--- Build the transport request. `config` is validated already.
-- Returns (request) or (nil, error).
function M.build_request(config, messages, opts, secrets)
    opts = opts or {}
    local problem = check_messages(messages)
    if problem then return nil, errors.new("invalid_config", problem, secrets) end

    local body = { model = config.model, messages = {}, stream = false }
    for i, m in ipairs(messages) do
        body.messages[i] = { role = m.role, content = m.content, name = m.name, tool_call_id = m.tool_call_id }
    end
    for _, key in ipairs(PASSTHROUGH) do
        if opts[key] ~= nil then body[key] = opts[key] end
    end

    if opts.schema ~= nil then
        if type(opts.schema) ~= "table" then
            return nil, errors.new("invalid_config", "schema must be a table", secrets)
        end
        if M.use_tools(config, opts) then
            local name = opts.tool_name or M.DEFAULT_TOOL_NAME
            body.tools = { {
                type = "function",
                ["function"] = {
                    name = name,
                    description = opts.tool_description or "Submit the chosen action.",
                    parameters = opts.schema,
                },
            } }
            body.tool_choice = { type = "function", ["function"] = { name = name } }
        elseif opts.json_mode then
            body.response_format = { type = "json_object" }
        end
    end

    local encoded = codec.encode(body)
    if not encoded then return nil, errors.new("invalid_config", "could not encode the request", secrets) end

    local headers = { ["Content-Type"] = "application/json", ["Accept"] = "application/json" }
    for k, v in pairs(config.headers or {}) do headers[k] = v end
    if config.api_key then headers["Authorization"] = "Bearer " .. config.api_key end

    return {
        url = M.endpoint(config.base_url, "/chat/completions"),
        method = "POST",
        headers = headers,
        body = encoded,
    }
end

--- True if tool calls should be used for structured output.
function M.use_tools(config, opts)
    if opts.tools ~= nil then return opts.tools ~= false end
    return config.tool_calls ~= false
end

--- Strip a Markdown code fence and return the first JSON object in `text`.
-- Returns (value) or (nil). Braces inside JSON strings are respected.
function M.extract_json(text)
    if type(text) ~= "string" then return nil end
    local trimmed = string.match(text, "^%s*(.-)%s*$")
    local fenced = string.match(trimmed, "^```[%w_%-]*%s*\n(.-)\n?```$")
    if fenced then trimmed = fenced end
    local value = codec.decode(trimmed)
    if type(value) == "table" then return value end

    local start = string.find(trimmed, "{", 1, true)
    while start do
        local depth, in_string, escaped = 0, false, false
        for i = start, #trimmed do
            local c = string.sub(trimmed, i, i)
            if in_string then
                if escaped then escaped = false
                elseif c == "\\" then escaped = true
                elseif c == '"' then in_string = false end
            elseif c == '"' then
                in_string = true
            elseif c == "{" then
                depth = depth + 1
            elseif c == "}" then
                depth = depth - 1
                if depth == 0 then
                    local candidate = codec.decode(string.sub(trimmed, start, i))
                    if type(candidate) == "table" then return candidate end
                    break
                end
            end
        end
        start = string.find(trimmed, "{", start + 1, true)
    end
    return nil
end

local function content_text(content)
    if type(content) == "string" then return content end
    if type(content) == "table" then
        -- Some servers return a list of content parts.
        local parts = {}
        for _, part in ipairs(content) do
            if type(part) == "table" and type(part.text) == "string" then parts[#parts + 1] = part.text end
        end
        return table.concat(parts)
    end
    return nil
end

local function find_tool_call(message, name)
    if type(message.tool_calls) ~= "table" then return nil end
    local first
    for _, call in ipairs(message.tool_calls) do
        local fn = type(call) == "table" and call["function"]
        if type(fn) == "table" then
            first = first or fn
            if fn.name == name then return fn end
        end
    end
    return first
end

local function error_from_body(err, secrets)
    local message = type(err) == "table" and err.message or err
    local code = type(err) == "table" and tonumber(err.code) or nil
    if code and code >= 400 then
        return errors.from_status(code, type(message) == "string" and message or nil, secrets)
    end
    local kind = type(err) == "table" and tostring(err.type or err.code or "") or ""
    local class = "server"
    if string.find(kind, "rate", 1, true) then class = "rate_limit"
    elseif string.find(kind, "auth", 1, true) or string.find(kind, "key", 1, true) then class = "auth" end
    return errors.new(class, "endpoint returned an error: " .. tostring(message or "unknown"), secrets)
end

--- Short, redacted message from an error body (for non-2xx responses).
function M.error_message(body_text)
    local decoded = codec.decode(body_text or "")
    if type(decoded) == "table" then
        local err = decoded.error
        if type(err) == "table" and type(err.message) == "string" then return err.message end
        if type(err) == "string" then return err end
        if type(decoded.message) == "string" then return decoded.message end
    end
    return nil
end

--- Parse a 2xx response body. Returns (result) or (nil, error).
-- result = { content, action, source = "tool_call"|"text"|nil, model,
--            finish_reason, usage }
function M.parse_response(body_text, opts, secrets)
    opts = opts or {}
    if type(body_text) ~= "string" or body_text == "" then
        return nil, errors.new("empty", "the endpoint returned an empty body", secrets)
    end
    local body = codec.decode(body_text)
    if type(body) ~= "table" then
        return nil, errors.new("malformed", "the response is not JSON", secrets)
    end
    if body.error ~= nil and body.choices == nil then
        return nil, error_from_body(body.error, secrets)
    end
    if type(body.choices) ~= "table" then
        return nil, errors.new("malformed", "the response has no choices", secrets)
    end
    local choice = body.choices[1]
    if choice == nil then
        return nil, errors.new("empty", "the response has no choices", secrets)
    end
    if type(choice) ~= "table" or type(choice.message) ~= "table" then
        return nil, errors.new("malformed", "the response has no message", secrets)
    end
    local message = choice.message
    local result = {
        model = type(body.model) == "string" and body.model or nil,
        finish_reason = choice.finish_reason,
        usage = type(body.usage) == "table" and body.usage or nil,
    }

    if type(message.refusal) == "string" and message.refusal ~= "" then
        return nil, errors.new("refusal", "the model refused: " .. message.refusal, secrets, { model = result.model })
    end
    if choice.finish_reason == "content_filter" then
        return nil, errors.new("refusal", "the reply was blocked by a content filter", secrets,
            { model = result.model })
    end

    local text = content_text(message.content)
    result.content = text
    local call = find_tool_call(message, opts.tool_name or M.DEFAULT_TOOL_NAME)

    if opts.schema == nil then
        if (text == nil or text == "") and call == nil then
            return nil, errors.new("empty", "the model returned no content", secrets, { model = result.model })
        end
        if call then result.tool_call = { name = call.name, arguments = call.arguments } end
        return result
    end

    local value
    if call then
        result.source = "tool_call"
        if type(call.arguments) == "table" then
            value = call.arguments
        else
            value = codec.decode(call.arguments or "")
        end
        if type(value) ~= "table" then
            return nil, errors.new("malformed", "the tool call arguments are not a JSON object", secrets,
                { model = result.model, source = "tool_call" })
        end
    elseif text ~= nil and text ~= "" then
        result.source = "text"
        value = M.extract_json(text)
        if value == nil then
            return nil, errors.new("malformed", "the reply contains no JSON object", secrets,
                { model = result.model, source = "text" })
        end
    else
        return nil, errors.new("empty", "the model returned no content or tool call", secrets,
            { model = result.model })
    end

    local ok, problems = schema.validate(opts.schema, value)
    if not ok then
        local details = {}
        for i, p in ipairs(problems) do details[i] = errors.redact(p, secrets) end
        return nil, errors.new("malformed", "the output does not match the action schema: " .. details[1], secrets,
            { model = result.model, source = result.source, details = details })
    end
    result.action = value
    return result
end

return M
