-- Standalone Lua test: lua tests/native_ds_bundle_test.lua
local mod = require("src.core.NativeDSMod")
local files, dirs = {}, {}
local base = "C:\\G1R\\eidos"
local appdata = "C:\\Users\\Test User\\AppData\\Roaming"
local source = base .. "\\mods\\gen5-shiny-control\\"
local function profile(name)
  return appdata .. "\\eidos\\profiles\\" .. name .. "\\mods\\gen5-shiny-control\\"
end
local payload = { ["settings.txt"] = "fixed 1/512", ["eidos_mod.txt"] = "manifest",
  ["gen5_shiny_control.dll"] = "dll", ["README.md"] = "readme" }
for name, value in pairs(payload) do files[source .. name] = value end
local api = {
  fileExists = function(path) return files[path] ~= nil end,
  environment = function(name) assert(name == "APPDATA"); return appdata end,
  ensureDirectory = function(path) dirs[path] = true; return true end,
  copyFile = function(from, to, exclusive)
    if not files[from] or (exclusive and files[to]) then return false end
    files[to] = files[from]
    return true
  end,
}
local black, white = profile("Black"), profile("White")
files[black .. "settings.txt"] = "old settings"
files[black .. "eidos_mod.txt"] = "old manifest"
local other = appdata .. "\\eidos\\profiles\\Black\\mods\\other\\settings.txt"
files[other] = "other mod"
local count = appdata .. "\\eidos\\profiles\\Black\\saves\\encounter-counter.txt"
files[count] = "42"
assert(mod.provision(base, api))
for _, dest in ipairs({black, white}) do
  for name, value in pairs(payload) do assert(files[dest .. name] == value) end
end
assert(files[black .. "settings.txt.g1r-before-512.bak"] == "old settings")
assert(files[black .. "eidos_mod.txt.g1r-before-512.bak"] == "old manifest")
assert(files[other] == "other mod" and files[count] == "42")
assert(mod.provision(base, api))
assert(files[black .. "settings.txt.g1r-before-512.bak"] == "old settings")
files[source .. "settings.txt"] = nil
files[black .. "settings.txt"] = "not overwritten on incomplete bundle"
assert(not mod.provision(base, api))
assert(files[black .. "settings.txt"] == "not overwritten on incomplete bundle")
files[source .. "settings.txt"] = payload["settings.txt"]

-- Exercise the launch path with injected Windows calls and LÖVE settings.
local override = ""
local launches, quits = 0, 0
api.available = function() return true end
api.modulePath = function() return "C:\\G1R\\gen1recomp.exe" end
api.dirOf = function(path) return path:match("^(.*)\\[^\\]+$") end
api.spawn = function(path, args)
  assert(files[path])
  if path == base .. "\\eidos.exe" then
    for _, dest in ipairs({black, white}) do
      assert(files[dest .. "settings.txt"] == payload["settings.txt"])
    end
  end
  assert(args[1] == "--standalone" and args[3]:match("^%-%-game="))
  launches = launches + 1
  return true
end
files[base .. "\\eidos.exe"] = "exe"
package.loaded["src.core.WinApi"] = api
package.loaded["src.core.Platform"] = { isDesktop = function() return true end }
love = { filesystem = { read = function() return override end,
    write = function(_, value) override = value; return true end },
  event = { quit = function() quits = quits + 1 end } }
local ds = require("src.core.NativeDS")
assert(ds.usingBundled())
assert(ds.launch("black"))
assert(ds.launch("white"))
assert(launches == 2 and quits == 2)
local copy = api.copyFile
api.copyFile = function() return false end
assert(not ds.launch("black"))
assert(launches == 2 and quits == 2)
override = "D:\\Dev\\eidos.exe"
files[override] = "external exe"
assert(not ds.usingBundled())
assert(ds.launch("white"))
assert(launches == 3 and quits == 3)
assert(ds.useBundled() and ds.usingBundled())
api.copyFile = copy
assert(ds.launch("white"))
assert(launches == 4 and quits == 4)
print("Gen 5 provisioning and both launch paths: PASS")
