print("DIAG package.path", package.path)
for _, m in ipairs({"luarocks.path", "luarocks.core.cfg", "luarocks.core.manif"}) do
  local ok, r = pcall(require, m); print("DIAG require", m, ok, ok and "" or tostring(r):sub(1,200))
end
local ok, cfg = pcall(require, "luarocks.core.cfg")
if ok then local a, b = cfg.init(); print("DIAG cfg.init", a, b and tostring(b):sub(1,200), "ext", cfg.lua_extension, "rocks_trees", cfg.rocks_trees and #cfg.rocks_trees) end
local mok, manif = pcall(require, "luarocks.core.manif")
if mok then local m, e = manif.fast_load_local_manifest("/usr/local/lib/luarocks/rocks-5.2"); print("DIAG manifest", m ~= nil, e) end
