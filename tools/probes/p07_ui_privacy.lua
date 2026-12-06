--[[
MeepleMesh probe P07: UI visibility, input fields, private messages and save /
sync leak paths (issue #1, claims UI-1..UI-12, SEC-1..SEC-4)

Paste as the Global script of a SEPARATE LOCAL TEST SAVE and Save & Play.
Best run as a local multiplayer session: host plus a second client seated at
Red (and ideally a third at Blue). Single-player results cover only the save
file checks; record the multiplayer rows as "blocked" if no second client.

Every marker below is a harmless test string assembled at runtime (so it does
not appear literally in this script, which is itself stored in the save).
NEVER type a real API key into this probe.

Steps:
  1. Host: type the TYPED marker (printed in chat by this probe) into the "plain" field and press Enter /
     click away. Do the same in the "masked?" field. Note whether the masked
     field shows dots (undocumented attribute; record "no effect" if not).
  2. Host: click the block's scripted input and type the OBJINPUT marker
     (printed in chat).
  3. Each client: record which panels and texts are visible to them, which
     chat / on-screen messages they received, and whether the ~ log tab shows
     the log() line.
  4. Host: save the game (Overwrite your test save). Search the save .json for
     each marker listed in the "markers" report line and record found / not
     found (see README for search commands).
]]

local ID = "[MM-PROBE P07] "

local function m(...) return table.concat({ "MMPROBE", ... }, "-") end

local MARK = {
    memory = m("MEMONLY", "P07"),
    notes = m("NOTES", "P07"),
    notebookRed = m("NOTEBOOK", "RED", "P07"),
    memo = m("MEMO", "P07"),
    redText = m("XMLTEXT", "RED", "P07"),
    redMsg = m("MSG", "RED", "P07"),
    hostPrint = m("PRINT", "P07"),
    hostLog = m("LOG", "P07"),
    setAttr = m("SETATTR", "P07"),
}

local function report(msg)
    print(ID .. msg)
    log(ID .. msg)
end

-- Called by the XML input fields. Reports only the length and whether the
-- value matches the expected test marker; never prints the typed value.
function probeTyped(player, value, id)
    value = value or ""
    local expected = m("TYPED", "P07")
    report("onEndEdit id=" .. tostring(id) .. " by host=" .. tostring(player and player.host)
        .. " len=" .. #value .. " matches_marker=" .. tostring(value == expected))
    local before = UI.getAttribute(id, "text")
    report("UI.getAttribute(text) after typing: " .. (before == nil and "nil"
        or ("len " .. #tostring(before) .. ", equals typed=" .. tostring(before == value))))
    local okClear = UI.setAttribute(id, "text", "")
    report("cleared field via setAttribute ok=" .. tostring(okClear))
end

function probeObjectInput(_obj, player_color, value, selected)
    if not selected then
        report("object input edited by " .. tostring(player_color) .. " len=" .. #(value or ""))
    end
end

local XML = [[
<Panel id="mmHostPanel" visibility="Host" width="420" height="230" color="#202020EE"
       rectAlignment="MiddleRight" offsetXY="-20 0">
  <VerticalLayout padding="10" spacing="6">
    <Text color="#FFFFFF" fontSize="16">MeepleMesh P07 (visibility=Host)</Text>
    <InputField id="mmPlain" placeholder="plain: type the TYPED marker" onEndEdit="probeTyped"/>
    <InputField id="mmMasked" contentType="Password" placeholder="masked?: type the TYPED marker" onEndEdit="probeTyped"/>
    <Text id="mmSetAttr" color="#FFFFFF">set-attribute target</Text>
  </VerticalLayout>
</Panel>
<Text id="mmRedOnly" visibility="Red" rectAlignment="UpperCenter" offsetXY="0 -80" fontSize="20" color="#FF4040">red</Text>
<Text id="mmAll" rectAlignment="UpperCenter" offsetXY="0 -110" fontSize="20" color="#FFFFFF">P07 visible to all</Text>
]]

function onLoad()
    report("Hands.hiding = " .. tostring(Hands.hiding) .. " (1 = owner only)")

    UI.setXml(XML)
    Wait.time(function()
        UI.setValue("mmRedOnly", MARK.redText)
        UI.setValue("mmSetAttr", MARK.setAttr)
    end, 1)

    Notes.setNotes(MARK.notes)
    local tab = Notes.addNotebookTab({ title = "MM P07 Red", body = MARK.notebookRed, color = "Red" })
    report("addNotebookTab(Red) index = " .. tostring(tab))

    spawnObjectData({
        data = { Name = "BlockSquare", Nickname = "MM probe P07", Memo = MARK.memo },
        position = { 0, 3, 0 },
        callback_function = function(obj)
            obj.createInput({
                input_function = "probeObjectInput", function_owner = Global,
                label = "type the OBJINPUT marker", position = { 0, 0.6, 0 },
                width = 2000, height = 300, font_size = 120,
            })
            report("block memo set: " .. tostring(obj.memo == MARK.memo))
        end,
    })

    printToColor(MARK.redMsg .. " (printToColor Red)", "Red", { 1, 0.3, 0.3 })
    broadcastToColor(MARK.redMsg .. " (broadcastToColor Red)", "Red", { 1, 0.3, 0.3 })
    print(MARK.hostPrint .. " (print: documented host-only)")
    log(MARK.hostLog .. " (log: documented host System Console)")

    local names = {}
    for k, v in pairs(MARK) do names[#names + 1] = k .. "=" .. v end
    table.sort(names)
    report("TYPED marker: " .. m("TYPED", "P07") .. "  OBJINPUT marker: " .. m("OBJINPUT", "P07"))
    report("other markers to search for in the save file: " .. table.concat(names, ", "))
    report("ready: follow the steps in the header comment")
end
