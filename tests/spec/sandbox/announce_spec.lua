-- sdk/sandbox/announce: plain-words announcements from public facts only,
-- and the SA-11 output filter for model text (issue #16). Mocked: the fake
-- table fixture; no TTS. Negative controls use the fixture's per-instance
-- secret strings, which occur nowhere else.
local fake_table = require("tests.fixtures.fake_table")
local reader = require("sdk.sandbox.reader")
local observe = require("sdk.sandbox.observe")
local announce = require("sdk.sandbox.announce")

describe("sdk/sandbox/announce", function()
    local t, records, handles, private

    local function rec(guid)
        for _, r in ipairs(records) do if r.guid == guid then return r end end
        error("no record " .. guid)
    end

    before_each(function()
        require("tts").install()
        t = fake_table.new()
        records = reader.read(t.api)
        handles = assert(require("sdk.sandbox.handles").new())
        handles:sync(records, function(r) return observe.is_public(r, t.private_areas) end)
        private = announce.private_strings(records, t.private_areas)
    end)
    after_each(function() require("tts").uninstall() end)

    describe("private_strings", function()
        it("holds every secret on the table, the asking seat's own included", function()
            local set = {}
            for _, s in ipairs(private) do set[s] = true end
            for _, s in ipairs(t.all_secrets()) do assert.is_true(set[s], "missing " .. s) end
            assert.is_nil(set["Soldier"])
            assert.is_nil(set["Main Board"])
        end)

        it("includes button words of non-public objects only (#90)", function()
            local p = announce.private_strings({
                { guid = "a", type = "Card", face_down = true, buttons = { { label = "Lbl", tooltip = "Tip secret",
                    click_function = "fnSecret" } } },
                { guid = "b", type = "Board", name = "Open", buttons = { { tooltip = "Public tip", click_function = "fnOpen" } } },
            })
            assert.same({ "Tip secret", "fnSecret", "Lbl" }, p)
        end)

        it("skips strings shorter than MIN_PRIVATE", function()
            local p = announce.private_strings({ { guid = "a", type = "Card", name = "Ax", face_down = true } })
            assert.same({}, p)
        end)
    end)

    describe("filter (SA-11)", function()
        it("redacts any seat-private name, case-insensitively", function()
            local blue = t.secrets.blue_hand[1]
            local text, red = announce.filter("Does Blue hold " .. string.upper(blue) .. "?", private)
            assert.is_true(red)
            assert.is_nil(string.find(string.lower(text), string.lower(blue), 1, true))
            assert.is_truthy(string.find(text, announce.REDACTED, 1, true))
        end)

        it("redacts the asking seat's own hidden cards, deck contents and hidden-zone objects", function()
            for _, s in ipairs({ t.secrets.red_hand[1], t.secrets.deck[2], t.secrets.hidden_zone[1],
                t.secrets.face_down[1], t.secrets.bag[1], t.secrets.red_area[1] }) do
                local text = announce.filter("Can I use " .. s .. " now?", private)
                assert.is_nil(string.find(text, s, 1, true), s)
            end
        end)

        it("withholds text that spells a private name with spaces or punctuation", function()
            local s = t.secrets.blue_hand[2]                     -- "Blue Hand Tunnel-K0001Q"
            local spaced = string.gsub(s, "(.)", "%1 ")
            local text, red = announce.filter("hint: " .. spaced, private)
            assert.is_true(red)
            assert.equal(announce.WITHHELD, text)
            local slug = string.lower(string.gsub(s, "%W", "_"))
            assert.equal(announce.WITHHELD, (announce.filter("is it " .. slug .. "?", private)))
        end)

        it("passes harmless text through, without chat formatting or control characters", function()
            local text, red = announce.filter("[ff0000]Which[-] area\nis the [b]start[/b]?", private)
            assert.is_false(red)
            assert.equal("Which area is the start?", text)
            assert.is_nil((announce.filter("   ", private)))
            assert.is_nil((announce.filter(nil, private)))
        end)

        it("redacts key shapes and bounds the length", function()
            local key = "sk-" .. "abcdefghijklmnopqrstuvwxyz123456" -- built at run time (forbidden-files check)
            local text = announce.filter("my key is " .. key .. " " .. string.rep("a", 900), private)
            assert.is_nil(string.find(text, "sk-abcdef", 1, true))
            assert.is_true(#text <= announce.MAX_TEXT + 3)
        end)
    end)

    describe("labels and announcements", function()
        it("names public objects only; hand, face-down and hidden objects by type", function()
            assert.equal("Soldier (" .. handles:handle("w00001") .. ")", announce.label(rec("w00001"), handles,
                t.private_areas, "Red"))
            assert.equal("a card from its hand", announce.label(rec("h00001"), handles, t.private_areas, "Red"))
            assert.equal("a card from its hand", announce.label(rec("h00002"), handles, t.private_areas, "Red"))
            assert.equal("a card", announce.label(rec("h00003"), handles, t.private_areas, "Red"))
            local fd = announce.label(rec("c00002"), handles, t.private_areas, "Red")
            assert.equal("a face-down card (" .. handles:opaque("c00002") .. ")", fd)
            assert.equal("a hidden token", announce.label(rec("v00001"), handles, t.private_areas, "Red"))
            assert.equal("a face-down card (" .. handles:opaque("s00002") .. ")",
                announce.label(rec("s00002"), handles, t.private_areas, "Red"))
            assert.equal("an object", announce.label(nil))
        end)

        it("words every verb plainly, never naming what a draw took", function()
            local p = { seat = "Red" }
            local function say(plan, words)
                for k, v in pairs(p) do plan[k] = plan[k] or v end
                words.seat = "Red"
                return announce.move(plan, words)
            end
            assert.equal("Red moved Soldier (s_1) to Region 2.",
                say({ verb = "move", target = { kind = "area", name = "Region 2" } }, { objects = { "Soldier (s_1)" } }))
            assert.equal("Red moved a, b onto X.",
                say({ verb = "move", target = { kind = "object" } }, { objects = { "a", "b" }, target = "X" }))
            assert.equal("Red moved a next to X.", say({ verb = "move", placement = "near",
                target = { kind = "object" } }, { objects = { "a" }, target = "X" }))
            assert.equal("Red flipped a.", say({ verb = "flip" }, { objects = { "a" } }))
            assert.equal("Red rotated a by 90 degrees.", say({ verb = "rotate", degrees = 90 }, { objects = { "a" } }))
            assert.equal("Red drew 2 cards from Shared Deck (d_9).",
                say({ verb = "draw", count = 2 }, { source = "Shared Deck (d_9)", count = 2 }))
            assert.equal("Red played a card from its hand to Region 1 face down.", say({ verb = "play", face_down = true,
                target = { kind = "area", name = "Region 1" } }, { objects = { "a card from its hand" } }))
            assert.equal("Red took 1 item from Bag into its hand.",
                say({ verb = "take", target = { kind = "hand" } }, { source = "Bag", count = 1 }))
            assert.equal("Red put a into Bag.", say({ verb = "put" }, { objects = { "a" }, target = "Bag" }))
            assert.equal("Red pressed the \"+1\" button on Track.", say({ verb = "press" }, { button = "+1", target = "Track" }))
            assert.equal("Red passes.", say({ verb = "pass" }, {}))
            assert.equal("Red ends its turn.", say({ verb = "end_turn" }, {}))
            assert.equal("Red asks the table: Ready?", say({ verb = "ask", to = "players" }, { question = "Ready?" }))
            assert.equal("Red asks the host: " .. announce.WITHHELD, say({ verb = "ask" }, {}))
            local many = {}
            for i = 1, 8 do many[i] = "o" .. i end
            assert.equal("Red flipped o1, o2, o3, o4, o5 and 3 more.", say({ verb = "flip" }, { objects = many }))
        end)
    end)
end)
