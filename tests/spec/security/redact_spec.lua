-- Log/feedback redaction (issue #5). Pure Lua, no TTS.
local redact = require("sdk.security.redact")
local ph = require("tests.spec.providers.helpers")

describe("sdk/security/redact", function()
    it("removes keys and given secrets, control characters, and truncates", function()
        assert.equal("x [REDACTED] y", redact.text("x " .. ph.KEY .. " y"))
        assert.equal("a [REDACTED]", redact.text("a hunter22", { "hunter22" }))
        assert.equal("a b", redact.text("a\nb"))
        assert.equal("abc...", redact.text("abcdef", nil, 3))
        assert.equal("", redact.text(nil))
        assert.equal("12", redact.text(12))
    end)
end)
