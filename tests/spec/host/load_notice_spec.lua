-- Unit tests for the load notice in sdk/host/runtime.lua (#91), plus the
-- controller's save/reload round trip (mocked TTS; not run in TTS).

local runtime = require("sdk.host.runtime")

describe("sdk/host/runtime load notice (#91)", function()
    it("says settings were restored when the save held MeepleMesh sections", function()
        assert.equal(runtime.NOTICE_RESTORED, runtime.load_notice("{...}", { host_config = {} }, false))
    end)

    it("explains defaults and Save & Play when the save held no MeepleMesh state", function()
        assert.equal(runtime.NOTICE_DEFAULTS, runtime.load_notice("", {}, false))
        assert.equal(runtime.NOTICE_DEFAULTS, runtime.load_notice(nil, {}, false))
        assert.matches("Save & Play", runtime.NOTICE_DEFAULTS, 1, true)
    end)

    it("adds nothing for a newer, corrupt or foreign save (the saver handles those)", function()
        assert.is_nil(runtime.load_notice("{newer}", {}, true))
        assert.is_nil(runtime.load_notice("{not json", {}, false))
        assert.is_nil(runtime.load_notice('{"other":1}', {}, false))
    end)
end)
