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
