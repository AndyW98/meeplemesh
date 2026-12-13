-- sdk/agents/messages.lua (issue #12): pure, no TTS.
local messages = require("sdk.agents.messages")

describe("agent messages for the host", function()
    local reasons = { "auth", "invalid_config", "provider_failed", "rate_limited", "timeout_exhausted", "invalid_exhausted",
        "observe_failed", "validate_failed", "apply_failed", "internal_error", nil }
    it("are short, name the seat, say what to do and carry nothing private", function()
        for i = 1, #reasons + 1 do
            local text = messages.awaiting("Red", reasons[i])
            assert.truthy(#text <= messages.MAX_LENGTH)
            assert.truthy(text:find("^Red's AI move needs you: "), text)
            assert.truthy(text:find("Retry AI move", 1, true), text)
            assert.falsy(text:find("http", 1, true))
        end
    end)
    it("never echoes a strange seat name", function()
        assert.equal(1, select(2, messages.awaiting("sk-<script>", "auth"):gsub("^An AI move", "")))
    end)
end)

describe("sdk.agents.messages.thinking (#105)", function()

    it("says plain 'AI thinking' at first, then what TTS may be waiting for", function()
        assert.equal("AI thinking (Red).", messages.thinking("Red", 2, "127.0.0.1:47326"))
        assert.equal("AI thinking (Red).", messages.thinking("Red", nil, nil))
        local late = messages.thinking("Red", 25.7, "127.0.0.1:47326")
        assert.truthy(late:find("for 25 s", 1, true), late)
        assert.truthy(late:find("allow 127.0.0.1:47326", 1, true), late)
        assert.truthy(late:find("shield icon", 1, true), late)
        assert.is_true(#late <= messages.MAX_LENGTH)
    end)

    it("never shows anything but a seat name and host:port", function()
        local t = messages.thinking("Red; drop", 30, "https://user:pw@evil/x")
        assert.truthy(t:find("an AI seat", 1, true))
        assert.truthy(t:find("the model's address", 1, true))
        assert.is_nil(t:find("pw", 1, true))
    end)
end)
