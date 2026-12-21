#!/usr/bin/env luajit
-- Read-only CLI for scanning Nintendo DS save images with external adapters.
-- Run from the repository root:
--   luajit tools/save_convert/scan_external.lua <save.sav> [adapter-id]
-- Adapter IDs: nds_dp, nds_pt, nds_hgss, nds_bw, nds_b2w2.

package.path = "./?.lua;" .. package.path

local ExternalSave = require("src.save_convert.ExternalSave")
local ExternalAdapters = require("src.save_convert.ExternalAdapters")

local function readFile(path)
  local file, err = io.open(path, "rb")
  if not file then error("cannot open " .. path .. ": " .. tostring(err)) end
  local bytes = file:read("*a")
  file:close()
  return bytes
end

local function showRecord(index, mon)
  local where = mon.location or {}
  local place
  if where.kind == "box" then
    place = ("Box %d, slot %d"):format(where.box or 0, where.slot or 0)
  elseif where.kind == "party" then
    place = ("Party slot %d"):format(where.slot or 0)
  else
    place = "Unknown location"
  end
  print(("%3d  #%03d  %-7s  %s"):format(
    index, tonumber(mon.species) or 0, mon.isShiny and "SHINY" or "", place))
end

local function main()
  local path, adapterId = arg[1], arg[2]
  if not path then
    io.stderr:write(
      "usage: luajit tools/save_convert/scan_external.lua <save.sav> [adapter-id]\n" ..
      "       adapter-id: nds_dp | nds_pt | nds_hgss | nds_bw | nds_b2w2\n")
    os.exit(2)
  end

  local installed, installError = ExternalAdapters.install(ExternalSave)
  if not installed then error(installError) end

  local bytes = readFile(path)
  local save, why = ExternalSave.read(bytes, adapterId)
  if not save then error(why) end

  print(("Detected: %s (Gen %d)"):format(save.title, save.generation))
  print(("Found %d Pokémon%s"):format(#save.records,
    save.readOnly and " · read-only scan" or ""))
  print(" #    Species  Shiny    Location")
  local shinies = 0
  for index, mon in ipairs(save.records) do
    showRecord(index, mon)
    if mon.isShiny then shinies = shinies + 1 end
  end
  print(("Shinies: %d"):format(shinies))
  for _, warning in ipairs(save.warnings or {}) do
    io.stderr:write("warning: ", warning, "\n")
  end
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  io.stderr:write(tostring(err), "\n")
  os.exit(1)
end
