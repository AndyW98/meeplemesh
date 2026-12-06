-- Unit tests (mocked: plain Lua 5.2, no TTS) for sdk/version.lua.

describe("sdk.version", function()
    local function fresh_version(build_info)
        package.loaded["sdk.version"] = nil
        package.loaded["sdk.build_info"] = nil
        package.preload["sdk.build_info"] = build_info and function() return build_info end or nil
        local v = require("sdk.version")
        package.preload["sdk.build_info"] = nil
        package.loaded["sdk.build_info"] = nil
        package.loaded["sdk.version"] = nil
        return v
    end

    it("falls back to the development version when unbundled", function()
        local v = fresh_version(nil)
        assert.equal("0.0.0-dev", v.version())
        assert.equal("dev", v.channel())
        assert.equal("MeepleMesh 0.0.0-dev (dev)", v.describe())
    end)

    it("reports the version and channel injected by the build", function()
        local v = fresh_version({ version = "1.2.3", channel = "stable" })
        assert.equal("1.2.3", v.version())
        assert.equal("stable", v.channel())
        assert.equal("MeepleMesh 1.2.3 (stable)", v.describe())
    end)

    it("ignores malformed build info", function()
        local v = fresh_version({ version = 123 })
        assert.equal("0.0.0-dev", v.version())
    end)

    describe("parse", function()
        local v = fresh_version(nil)

        it("parses release, prerelease and build metadata", function()
            assert.same({ major = 1, minor = 2, patch = 3, prerelease = {} }, v.parse("1.2.3"))
            assert.same({ major = 1, minor = 0, patch = 0, prerelease = { "beta", 2 } },
                v.parse("v1.0.0-beta.2"))
            assert.same({ major = 0, minor = 0, patch = 0, prerelease = { "dev" } },
                v.parse("0.0.0-dev+abc.1"))
        end)

        it("rejects non-versions", function()
            assert.is_nil(v.parse("1.2"))
            assert.is_nil(v.parse("one.two.three"))
            assert.is_nil(v.parse("1.2.3-"))
            assert.is_nil(v.parse(nil))
        end)
    end)

    describe("compare", function()
        local v = fresh_version(nil)

        it("orders by semver precedence", function()
            assert.equal(-1, v.compare("1.2.3", "1.2.4"))
            assert.equal(1, v.compare("2.0.0", "1.99.99"))
            assert.equal(0, v.compare("1.2.3", "v1.2.3+meta"))
            assert.equal(-1, v.compare("1.0.0-beta", "1.0.0"))
            assert.equal(1, v.compare("1.0.0", "1.0.0-rc.1"))
            assert.equal(-1, v.compare("1.0.0-alpha", "1.0.0-alpha.1"))
            assert.equal(-1, v.compare("1.0.0-alpha.1", "1.0.0-alpha.beta"))
            assert.equal(-1, v.compare("1.0.0-beta.2", "1.0.0-beta.11"))
            assert.equal(1, v.compare("1.0.0-rc.1", "1.0.0-beta.11"))
            assert.equal(0, v.compare("1.0.0-rc.1", "1.0.0-rc.1"))
        end)

        it("returns nil and a reason for invalid input", function()
            local result, err = v.compare("x", "1.0.0")
            assert.is_nil(result)
            assert.matches("not a semantic version", err)
            assert.is_nil((v.compare("1.0.0", "y")))
        end)
    end)
end)
