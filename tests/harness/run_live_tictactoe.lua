-- OWNER-RUN ONLY (issue #11): plays headless tic-tac-toe games against a REAL
-- model endpoint and writes metrics under build/live/ (git-ignored).
-- Never run by CI or `make check`. See tests/harness/live_tictactoe.lua and
-- docs/testing/iteration-3-in-game.md. Run from the repository root:
--
--   MM_LIVE_KEY=... make live-harness ENDPOINT=https://host/v1 MODEL=name TYPE=cloud KEY_ENV=MM_LIVE_KEY
--
-- The key is read by tools/live/http_post.py from the environment variable
-- named by --key-env; it is never an argument and never printed.

package.path = "./?.lua;./tests/stubs/?.lua;" .. package.path

local live = require("tests.harness.live_tictactoe")

local options, problem = live.parse_args(arg)
if not options then
    io.stderr:write("live harness: " .. problem .. "\n" .. live.USAGE .. "\n")
    os.exit(2)
end
options.out = options.out or ("build/live/tictactoe-" .. os.date("%Y%m%d-%H%M%S") .. ".json")

io.write(string.format("live harness (NOT TTS): %s endpoint %s, model %s, %d game(s), cap %d requests per game\n",
    options.endpoint_type, options.endpoint:match("^https?://[^/]+"), options.model, options.games,
    options.max_requests))

local report = live.play(options)
local ok, json_path, csv_path = live.write_report(report, options.out)
if not ok then
    io.stderr:write("live harness: " .. json_path .. "\n")
    os.exit(1)
end

local s = report.summary
for _, g in ipairs(report.games) do
    io.write(string.format("game %d: %s%s in %d moves%s\n", g.game, g.status, g.winner and (" " .. g.winner) or "",
        g.moves, g.stopped_by_request_cap and " (stopped by request cap)" or ""))
end
io.write(string.format("moves %d, requests %d, legal-action rate %s, retries %d, http errors %d, "
    .. "latency ms mean %s p95 %s max %s\n", s.moves, s.requests,
    s.legal_action_rate and string.format("%.0f%%", s.legal_action_rate * 100) or "n/a", s.retries, s.http_errors,
    tostring(s.latency_ms_mean or "n/a"), tostring(s.latency_ms_p95 or "n/a"), tostring(s.latency_ms_max or "n/a")))
io.write("wrote " .. json_path .. " and " .. csv_path .. "\n")
if report.error then
    io.stderr:write("live harness error: " .. report.error .. "\n")
    os.exit(1)
end
