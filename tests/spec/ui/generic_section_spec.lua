-- Unit tests for sdk/ui/generic_section.lua (pure Lua, no TTS). MOCK: the
-- generic-mode controls are plain functions recording their calls.

local section_mod = require("sdk.ui.generic_section")

describe("sdk/ui/generic_section", function()
    local calls, controls, section

    local function render()
        local d = {}
        section.render(nil, d)
        return d
    end

    before_each(function()
        calls = {}
        local function rec(name, result, why)
            return function(...)
                calls[#calls + 1] = { name, ... }
                return result, why
            end
        end
        controls = {
            status = function() return { turn = "Whose turn: Red (AI)", ai = "AI running.", ai_level = "info",
                ai_running = true, can_retry = false, can_continue = false } end,
            questions = function() return { { seat = "Red", question = "Which way?", to = "players" } } end,
            moves = function() return { { id = "m2", seat = "Red", text = "Red flipped a card.", state = "disputed" },
                { id = "m1", seat = "Red", text = "Red passes.", state = "done" } } end,
            buttons = function() return { rows = { { text = "track_1: +1", allowed = true } }, page = 1, pages = 2,
                found = 5 } end,
        }
        for _, n in ipairs({ "next_seat", "clear_turn", "toggle_ai", "retry", "continue_turn", "answer", "skip",
            "object", "revert", "scan_buttons", "toggle_button", "toggle_button_direct", "next_button_page" }) do
            controls[n] = rec(n, true)
        end
        section = section_mod.new({ game = controls })
    end)

    it("needs every control", function()
        controls.skip = nil
        assert.has_error(function() section_mod.new({ game = controls }) end)
    end)

    it("renders status, questions, moves and buttons", function()
        local d = render()
        assert.equal("true", d.mm_gen_root.active)
        assert.equal("Pause AI", d.mm_gen_ai.text)
        assert.equal("Red (to the table): Which way?", d.mm_gen_q_text_1.value)
        assert.equal("false", d.mm_gen_q_row_2.active)
        assert.equal("Red flipped a card. [disputed]", d.mm_gen_mv_text_1.value)
        assert.equal("false", d.mm_gen_mv_object_1.interactable)
        assert.equal("true", d.mm_gen_mv_revert_1.interactable)
        assert.equal("true", d.mm_gen_mv_object_2.interactable)
        assert.equal("Allowed", d.mm_gen_btn_allow_1.text)
        assert.equal("true", d.mm_gen_btn_mode_1.active) -- #89: allowed rows get the mode switch
        assert.equal("Ask a person", d.mm_gen_btn_mode_1.text)
        assert.equal("true", d.mm_gen_btn_more.active)
        assert.matches("5 buttons found, page 1 of 2", d.mm_gen_btn_info.value)
        assert.equal("false", d.mm_gen_error.active)
    end)

    it("labels a direct button and hides the switch on buttons that are not allowed (#89)", function()
        controls.buttons = function() return { rows = { { text = "a: +1", allowed = true, direct = true },
            { text = "b: #0", allowed = false } }, page = 1, pages = 1, found = 2 } end
        local d = render()
        assert.equal("AI presses", d.mm_gen_btn_mode_1.text)
        assert.equal("false", d.mm_gen_btn_mode_2.active)
    end)

    it("hides itself when the status fails", function()
        controls.status = function() error("boom") end
        assert.equal("false", render().mm_gen_root.active)
    end)

    it("routes row clicks to the control with the row's item and the clicking colour", function()
        local host = { color = "White" }
        section.on_click(nil, host, "mm_gen_mv_object_2")
        section.on_click(nil, host, "mm_gen_mv_revert_1")
        section.on_click(nil, host, "mm_gen_q_skip_1")
        section.on_click(nil, host, "mm_gen_q_skip_2") -- no question in that row: nothing
        section.on_click(nil, host, "mm_gen_btn_allow_3")
        section.on_click(nil, host, "mm_gen_btn_mode_2")
        assert.same({ { "object", "m1", "White" }, { "revert", "m2" }, { "skip", "Red" }, { "toggle_button", 3 },
            { "toggle_button_direct", 2 } }, calls)
    end)

    it("submits a non-empty answer and forces the field to be emptied", function()
        local ctrl = { applied = { ["mm_gen_q_answer_1\0text"] = "" } }
        section.on_end_edit(ctrl, { color = "White" }, "  ", "mm_gen_q_answer_1")
        assert.same({}, calls)
        section.on_end_edit(ctrl, { color = "White" }, "left", "mm_gen_q_answer_1")
        assert.same({ { "answer", "Red", "left", "White" } }, calls)
        assert.is_nil(ctrl.applied["mm_gen_q_answer_1\0text"])
    end)

    it("shows why a control refused, and folds", function()
        controls.revert = function() return nil, "Could not revert: unknown move" end
        section.on_click(nil, {}, "mm_gen_mv_revert_1")
        local d = render()
        assert.equal("true", d.mm_gen_notice.active)
        assert.equal("Could not revert: unknown move", d.mm_gen_notice.value)
        section.on_click(nil, {}, "mm_gen_min")
        assert.equal("false", render().mm_gen_body.active)
    end)

    it("Hide shrinks the window to its title bar and Show restores the full height (#88)", function()
        local d = render()
        assert.equal("620", d.mm_gen_root.height)
        assert.equal("Hide", d.mm_gen_min.text)
        section.on_click(nil, {}, "mm_gen_min")
        d = render()
        assert.equal("50", d.mm_gen_root.height)
        assert.equal("Show", d.mm_gen_min.text) -- title bar and Show button stay
        assert.equal("true", d.mm_gen_root.active)
        section.on_click(nil, {}, "mm_gen_min")
        d = render()
        assert.equal("620", d.mm_gen_root.height)
        assert.equal("Hide", d.mm_gen_min.text)
    end)
end)
