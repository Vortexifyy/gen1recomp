-- Install the managed Gen 5 mod into Eidos's per-game profiles before launch.
-- No ROMs, save files, encounter totals or other mods are touched.
local M = {}

local folder = "gen5-shiny-control"
local files = { "gen5_shiny_control.dll", "README.md", "settings.txt", "eidos_mod.txt" }

function M.provision(eidosDir, api)
  local source = eidosDir .. "\\mods\\" .. folder
  for _, file in ipairs(files) do
    if not api.fileExists(source .. "\\" .. file) then
      return nil, "Bundled Gen 5 shiny mod is incomplete (" .. file .. "). Re-extract the full G1R ZIP."
    end
  end
  local appdata = api.environment("APPDATA")
  if not appdata or appdata == "" then
    return nil, "G1R could not locate the Windows AppData folder."
  end

  for _, profile in ipairs({ "Black", "White" }) do
    local dest = appdata .. "\\eidos\\profiles\\" .. profile .. "\\mods\\" .. folder
    if not api.ensureDirectory(dest) then
      return nil, "Could not create the Eidos " .. profile .. " mod folder: " .. dest
    end
    -- Keep the first prior manifest/schema as a backup on upgrade. The mod
    -- loader ignores these filenames. Do not modify mods.ini or save data.
    for _, file in ipairs({ "settings.txt", "eidos_mod.txt" }) do
      local old = dest .. "\\" .. file
      local backup = old .. ".g1r-before-512.bak"
      if api.fileExists(old) and not api.fileExists(backup) then
        if not api.copyFile(old, backup, true) then
          return nil, "Could not back up the existing Eidos " .. profile .. " " .. file
        end
      end
    end
    for _, file in ipairs(files) do
      if not api.copyFile(source .. "\\" .. file, dest .. "\\" .. file, false) then
        return nil, "Could not install the Gen 5 shiny mod for " .. profile .. " (" .. file .. "). Close Eidos and try again."
      end
    end
  end
  return true
end

return M
