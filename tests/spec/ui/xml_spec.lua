-- Unit tests for sdk/ui/xml.lua (issue #66). Pure Lua; no TTS involved.

local xml = require("sdk.ui.xml")

local function read(path)
    local fh = assert(io.open(path, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

describe("sdk/ui/xml parse", function()
    it("reads elements, attributes, text, comments and entities", function()
        local list = assert(xml.parse([[
<?xml version="1.0"?>
<!-- a comment with <tags> -->
<Panel id="p" color='#FFF'>
  <Text id="t" fontSize="13">Tom &amp; Jerry &lt;3 &#65;&#x42;</Text>
  <Button id="b" onClick="mmUiClick"/>
</Panel>
<Text>second</Text>
]]))
        assert.equal(2, #list)
        assert.same({ id = "p", color = "#FFF" }, list[1].attributes)
        assert.equal("Tom & Jerry <3 AB", list[1].children[1].value)
        assert.equal("Button", list[1].children[2].tag)
        assert.same({}, list[1].children[2].children)
        assert.equal("second", list[2].value)
        assert.equal(4, xml.count(list))
    end)

    it("reads the shipped panel (mod/global.xml) with every id", function()
        local text = read("mod/global.xml")
        local list = assert(xml.parse(text))
        local ids = xml.ids(list)
        local expected = 0
        for id in text:gmatch('%sid="([^"]+)"') do
            expected = expected + 1
            assert.is_true(ids[id], id)
        end
        local got = 0
        for _ in pairs(ids) do got = got + 1 end
        assert.equal(expected, got)
        assert.is_true(ids.mm_toggle and ids.mm_panel)
        assert.equal("Defaults", list[1].tag)
    end)

    it("rejects malformed input without raising", function()
        for _, bad in ipairs({ "<a>", "<a></b>", "</a>", "text", "<a x=1/>", "<a x='1/>", "<!-- open",
            "<a>&bogus;</a>", '<a x="1" x="2"/>', 42 }) do
            local list, err = xml.parse(bad)
            assert.is_nil(list, tostring(bad))
            assert.is_string(err)
        end
    end)

    it("refuses nesting deeper than MAX_DEPTH", function()
        local deep = string.rep("<a>", xml.MAX_DEPTH + 2) .. string.rep("</a>", xml.MAX_DEPTH + 2)
        assert.is_nil((xml.parse(deep)))
    end)
end)

describe("sdk/ui/xml inline_defaults", function()
    it("resolves own > class > tag defaults and drops <Defaults>", function()
        local list = assert(xml.parse([[
<Defaults>
  <Button fontSize="13" colors="tag" textColor="tag"/>
  <Button class="primary" colors="class" fontStyle="Bold"/>
  <Button class="big" fontSize="20"/>
</Defaults>
<Button id="a">a</Button>
<Button id="b" class="primary">b</Button>
<Button id="c" class="primary big" colors="own">c</Button>
<Text id="d">d</Text>
]]))
        local out = xml.inline_defaults(list)
        assert.equal(4, #out)
        local by = {}
        xml.walk(out, function(el) by[el.attributes.id] = el.attributes end)
        assert.same({ id = "a", fontSize = "13", colors = "tag", textColor = "tag" }, by.a)
        assert.same({ id = "b", class = "primary", fontSize = "13", colors = "class", textColor = "tag",
            fontStyle = "Bold" }, by.b)
        assert.same({ id = "c", class = "primary big", fontSize = "20", colors = "own", textColor = "tag",
            fontStyle = "Bold" }, by.c)
        assert.same({ id = "d" }, by.d)
        -- the input is untouched
        assert.equal("Defaults", list[1].tag)
        assert.is_nil(list[2].attributes.fontSize)
    end)

    it("leaves no <Defaults> in the shipped panel", function()
        local out = xml.inline_defaults(assert(xml.parse(read("mod/global.xml"))))
        xml.walk(out, function(el) assert.not_equal("Defaults", el.tag) end)
    end)
end)

describe("sdk/ui/xml route_handlers", function()
    it("prefixes plain handler names with the owner and keeps routed ones", function()
        local list = assert(xml.parse(
            '<Panel><Button onClick="mmUiClick"/><InputField onEndEdit="mmUiEndEdit" onValueChanged="Global/x"/></Panel>'))
        xml.route_handlers(list, "abc123")
        assert.equal("abc123/mmUiClick", list[1].children[1].attributes.onClick)
        assert.equal("abc123/mmUiEndEdit", list[1].children[2].attributes.onEndEdit)
        assert.equal("Global/x", list[1].children[2].attributes.onValueChanged)
        assert.has_error(function() xml.route_handlers(list, "") end)
    end)
end)
