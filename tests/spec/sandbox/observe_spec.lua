-- sdk/sandbox/observe (issue #15): per-seat views and their privacy rules.
-- Mocked: the fake table fixture (tests/fixtures/fake_table.lua) and the TTS
-- JSON stub; nothing here runs in TTS.
local tts = require("tts")
local fake_table = require("tests.fixtures.fake_table")

describe("sdk/sandbox/observe", function()
    local observe, reader, handles_mod, observation, codec

    before_each(function()
        tts.install()
        observe = require("sdk.sandbox.observe")
        reader = require("sdk.sandbox.reader")
        handles_mod = require("sdk.sandbox.handles")
        observation = require("sdk.security.observation")
        codec = require("sdk.providers.codec")
    end)
    after_each(function() tts.uninstall() end)

    local function view_of(t, seat, extra, h)
        h = h or handles_mod.new()
        local options = { seat = seat, private_areas = t.private_areas }
        for k, v in pairs(extra or {}) do options[k] = v end
        return assert(observe.build((reader.read(t.api)), h, options)), h
    end

    local function has(text, s) return string.find(text, s, 1, true) ~= nil end

    -- The prompt actually sent for this view (through sdk/security/observation).
    local function prompt(view, seat)
        local sealed = assert(observation.capture({ observe = function() return view end }, seat))
        local parts = {}
        for _, m in ipairs(observation.build_messages(sealed, {})) do parts[#parts + 1] = m.content end
        return table.concat(parts, "\n")
    end

    local function assert_no(text, list, what)
        for _, s in ipairs(list) do assert.is_false(has(text, s), what .. " leaked: " .. s) end
    end

    it("shows public objects, the own hand and own private area in full", function()
        local t = fake_table.new()
        local view = view_of(t, "Red")
        local text = codec.encode(view)
        for _, s in ipairs(t.secrets.red_hand) do assert.is_true(has(text, s), s) end
        assert.is_true(has(text, t.secrets.red_area[1]))
        assert.is_true(has(text, "Soldier; tags: Unit, Infantry; figure; orange tint"))
        assert.is_true(has(text, "Score Track; token; buttons: #0 +1, #1 -1"))
        assert.is_true(has(text, "Shared Deck; deck; face down; deck of 3 cards"))
        assert.is_true(has(text, "Unit Bag; bag; holds 1 item"))
        assert.equal(2, #view.your_hand)
        local locations = {}
        for _, a in ipairs(view.areas) do locations[#locations + 1] = a.location end
        assert.same({ "held by Blue", "in Red Reserve", "in Region 1", "in Region 2", "on the table" },
            locations)
    end)

    it("shows button tooltips and click functions only where the seat may see the object (#90)", function()
        local t = fake_table.new()
        local function btn(tag)
            return { { tooltip = "Tip" .. tag .. t.token, click_function = "fn" .. tag .. t.token } }
        end
        t.add({ guid = "p00001", type = "Board", name = "Public Board", buttons = btn("Public") })
        t.add({ guid = "p00002", type = "Card", name = "Down", face_down = true, buttons = btn("FaceDown") })
        t.add({ guid = "p00003", type = "Generic", name = "Vaulted", zones = { "Blue Vault" }, buttons = btn("Hidden") })
        t.add({ guid = "p00004", type = "Generic", name = "Reserve", zones = { "Blue Reserve" }, buttons = btn("BlueArea") })
        t.add({ guid = "p00005", type = "Card", name = "Blue Card", buttons = btn("BlueHand") })
        t.add({ guid = "p00006", type = "Card", name = "Red Card", buttons = btn("RedHand") })
        t.to_hand("p00005", "Blue")
        t.to_hand("p00006", "Red")
        local view = view_of(t, "Red")
        local text = prompt(view, "Red")
        assert.is_true(has(text, "#0 (no label; tooltip: TipPublic" .. t.token .. "; function: fnPublic" .. t.token .. ")"))
        assert.is_true(has(text, "TipRedHand" .. t.token)) -- the seat's own hand: in full
        for _, tag in ipairs({ "FaceDown", "Hidden", "BlueArea", "BlueHand" }) do
            assert.is_false(has(text, "Tip" .. tag), tag)
            assert.is_false(has(text, "fn" .. tag), tag)
        end
        -- Blue sees its own private area's buttons, never Red's hand
        local blue = prompt((view_of(t, "Blue")), "Blue")
        assert.is_true(has(blue, "TipBlueArea" .. t.token))
        assert.is_false(has(blue, "TipRedHand"))
    end)

    it("never shows another seat's hand, face-down names, deck/bag contents or hidden zones", function()
        local t = fake_table.new()
        for _, seat in ipairs({ "Red", "Blue" }) do
            local view = view_of(t, seat, { labels = { c00002 = "LABEL-" .. t.token } })
            local text = codec.encode(view) .. "\n" .. prompt(view, seat)
            local other = seat == "Red" and "blue" or "red"
            assert_no(text, t.secrets[other .. "_hand"], seat .. " other hand")
            assert_no(text, t.secrets[other .. "_area"], seat .. " other private area")
            assert_no(text, t.secrets.face_down, seat .. " face-down")
            assert_no(text, t.secrets.deck, seat .. " deck contents")
            assert_no(text, t.secrets.bag, seat .. " bag contents")
            assert_no(text, t.secrets.hidden_zone, seat .. " hidden zone")
            assert.is_false(has(text, "LABEL-" .. t.token), "label on a face-down card")
            assert.is_false(has(text, "Blue Vault"))
            assert.is_true(has(text, "face-down card"))
        end
    end)

    it("strips deck and bag entry names itself, even if describe would show them", function()
        local t = fake_table.new()
        local describe_mod = require("sdk.sandbox.describe")
        local original = describe_mod.object
        -- MOCK: a describe that always renders contents names (a broken second guard).
        describe_mod.object = function(r, o)
            o = o or {}
            o.show_contents = true
            return original(r, o)
        end
        local ok, text = pcall(function() return codec.encode(view_of(t, "Red")) end)
        describe_mod.object = original
        assert.is_true(ok, text)
        assert_no(text, t.secrets.deck, "deck contents")
        assert_no(text, t.secrets.bag, "bag contents")
    end)

    it("counts other hands and other private areas", function()
        local t = fake_table.new()
        local red = view_of(t, "Red")
        assert.same({ { seat = "Blue", count = 3 } }, red.other_hands)
        assert.same({ { area = "Blue Reserve", count = 1 } }, red.private_areas)
        local blue = view_of(t, "Blue")
        assert.same({ { seat = "Red", count = 2 } }, blue.other_hands)
        t.private_areas[2].show_count = false
        assert.same({}, view_of(t, "Red").private_areas)
    end)

    it("reports whose turn it is, or that it is unknown", function()
        local t = fake_table.new()
        assert.equal("Blue", view_of(t, "Red", { active_seat = "Blue" }).active_seat)
        local view = view_of(t, "Red")
        assert.equal("unknown", view.active_seat)
        assert.is_true(has(table.concat(view.notes, " "), "host sets the active seat"))
    end)

    it("counts objects with no usable name", function()
        local t = fake_table.new()
        local view, h = view_of(t, "Red")
        assert.is_true(has(view.notes[1], "2 of "))
        assert.is_true(has(view.notes[1], "unknown_"))
        assert.equal(2, h:stats().unnamed)
    end)

    it("never puts coordinates or GUIDs in the view", function()
        local t = fake_table.new()
        local text = codec.encode(view_of(t, "Red"))
        assert.is_false(has(text, "1.23"))
        assert.is_false(has(text, "7.89"))
        assert.is_false(has(text, "w00001"))
        assert.is_false(has(text, "c00002"))
    end)

    it("keeps handles stable across reads, flips and state changes", function()
        local t = fake_table.new()
        local view, h = view_of(t, "Red")
        local soldier = h:handle("w00001")
        assert.matches("^soldier_%d+$", soldier)
        assert.is_true(has(codec.encode(view), soldier .. ": Soldier"))
        -- A state change gives the object a new GUID (audit OBJ-7).
        t.change_guid("w00001", "w99999")
        h:rebind("w00001", "w99999")
        view = view_of(t, "Red", nil, h)
        assert.equal(soldier, h:handle("w99999"))
        assert.is_true(has(codec.encode(view), soldier .. ": Soldier"))
        -- A public card flipped face down shows under its name-free alias.
        local spy = h:handle("c00001")
        assert.matches("^public_card_spy_%d+$", spy)
        t.flip("c00001")
        local text = codec.encode(view_of(t, "Red", nil, h))
        assert.is_false(has(text, spy))
        assert.is_false(has(text, "Public Card Spy"))
        assert.is_true(has(text, h:opaque("c00001") .. ": face-down card"))
    end)

    it("does not leak a hand card's name through its handle once it is played face down", function()
        local t = fake_table.new()
        local h = handles_mod.new()
        view_of(t, "Blue", nil, h) -- first sight: in Blue's hand
        local handle = h:handle("h00003")
        assert.is_false(has(handle, "blue"))
        t.to_table("h00003", { "Region 1" })
        t.flip("h00003")
        local text = codec.encode(view_of(t, "Red", nil, h))
        assert.is_false(has(text, t.secrets.blue_hand[1]))
        assert.is_true(has(text, h:opaque("h00003") .. ": face-down card"))
        assert.is_false(has(codec.encode(h:serialize()), t.token))
    end)

    it("summarises a large table within the bounds", function()
        local t = fake_table.new()
        for i = 1, 600 do
            t.add({ guid = string.format("n%05d", i), type = "Generic", name = "Token " .. i,
                zones = { "Zone " .. (i % 50) } })
        end
        local view = view_of(t, "Red")
        local text = codec.encode(view)
        assert.is_true(#text < 16000, "view is " .. #text .. " bytes")
        assert.is_true(has(table.concat(view.notes, " "), "summarised"))
        assert.is_truthy(observation.capture({ observe = function() return view end }, "Red"))
    end)

    it("rejects bad options", function()
        local h = handles_mod.new()
        assert.is_nil((observe.build({}, h, {})))
        assert.is_nil((observe.build({}, nil, { seat = "Red" })))
        assert.is_nil((observe.build({}, h, { seat = "Red", private_areas = "x" })))
        assert.is_table((observe.build(nil, h, { seat = "Red" })))
    end)
end)
