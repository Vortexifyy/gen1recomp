-- Native Nintendo DS backend adapter for Project Holon's Eidos.
--
-- Eidos is a separately installed native recompilation, not a DS emulator.
-- This module deliberately owns no ROM data or save data: Eidos keeps those
-- in its own per-user profiles. The launcher stores only the selected Eidos
-- executable path in G1R's save directory.
--
-- The launcher UI can call configure(path) after a file picker, then launch()
-- from a Pokémon Black / White library card.

local Platform = require("src.core.Platform")

local NativeDS = {}

NativeDS.EIDOS_VERSION = "0.2.9"
NativeDS.GAMES = {
  black = { id = "black", name = "Pokémon Black" },
  white = { id = "white", name = "Pokémon White" },
}
NativeDS.LAYOUTS = {
  remaster = { "--layout", "one" },
  classic = { "--two-screens" },
  game = {},
}
NativeDS.WINDOWS = {
  game = {},
  windowed = { "--windowed" },
  fullscreen = { "--fullscreen" },
  borderless = { "--borderless" },
}

local CONFIG_FILE = "native-ds/eidos-path.txt"

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function savePath()
  local fs = love and love.filesystem
  if not (fs and fs.read) then return nil end
  local ok, value = pcall(fs.read, CONFIG_FILE)
  if not ok or type(value) ~= "string" then return nil end
  value = trim(value)
  return value ~= "" and value or nil
end

local function isFile(path)
  if type(path) ~= "string" or path == "" then return false end
  local f = io.open(path, "rb")
  if not f then return false end
  f:close()
  return true
end

function NativeDS.executablePath()
  return savePath()
end

function NativeDS.isConfigured()
  local path = savePath()
  return path ~= nil and isFile(path)
end

-- Store an explicit executable selected by the player. Never download or
-- execute an unverified binary automatically.
function NativeDS.configure(executable)
  if not Platform.isDesktop() then
    return nil, "Native Black/White launching is currently desktop-only."
  end
  executable = trim(executable)
  if executable == "" then return nil, "Select the Eidos executable." end
  if not executable:lower():match("[/\\]eidos%.exe$") then
    return nil, "Select eidos.exe from the official Eidos standalone package."
  end
  if not isFile(executable) then
    return nil, "The selected eidos.exe could not be found."
  end
  local fs = love and love.filesystem
  if not (fs and fs.createDirectory and fs.write) then
    return nil, "G1R cannot access its settings folder."
  end
  local okDir, created = pcall(fs.createDirectory, "native-ds")
  if not okDir or created == false then
    return nil, "Could not create the Native DS settings folder."
  end
  local okWrite, result = pcall(fs.write, CONFIG_FILE, executable)
  if not okWrite or result == false or result == nil then
    return nil, "Could not save the Eidos executable path."
  end
  return true
end

function NativeDS.launch(game, options)
  options = type(options) == "table" and options or {}
  local selected = NativeDS.GAMES[game]
  if not selected then return nil, "Choose Pokémon Black or Pokémon White." end
  if not Platform.isDesktop() then
    return nil, "Native Black/White launching is currently desktop-only."
  end

  local executable = savePath()
  if not executable or not isFile(executable) then
    return nil, "Eidos is not configured. Locate eidos.exe from the official standalone package first."
  end

  local layout = NativeDS.LAYOUTS[options.layout or "remaster"]
  local window = NativeDS.WINDOWS[options.window or "game"]
  if not layout or not window then return nil, "Invalid Eidos display setting." end

  local WinApi = require("src.core.WinApi")
  if not WinApi.available() then
    return nil, "G1R could not access the Windows process launcher."
  end

  local args = { "--standalone", "--window", "--game=" .. selected.id }
  for _, arg in ipairs(window) do args[#args + 1] = arg end
  for _, arg in ipairs(layout) do args[#args + 1] = arg end

  local ok = WinApi.spawn(executable, args, {
    cwd = WinApi.dirOf(executable),
  })
  if not ok then return nil, "G1R could not start Eidos. Check that the selected installation is complete." end

  -- Eidos is a separate native game window. Leaving G1R running in the
  -- background can cause overlapping keyboard/controller handling, so close
  -- the launcher only after Windows confirms that Eidos was started.
  if love and love.event and type(love.event.quit) == "function" then
    love.event.quit()
  end
  return true
end

return NativeDS
