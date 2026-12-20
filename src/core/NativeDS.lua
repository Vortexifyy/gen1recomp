-- Native Nintendo DS backend adapter for Project Holon's Eidos.
--
-- Eidos is a bundled native recompilation, not a DS emulator. Eidos owns
-- ROM extraction, profiles, and save data. Release builds place eidos.exe in
-- an "eidos" folder beside the G1R executable; a saved external path remains
-- available as a development override.

local Platform = require("src.core.Platform")

local NativeDS = {}

NativeDS.EIDOS_VERSION = "0.2.10"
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
  local WinApi = require("src.core.WinApi")
  if WinApi.available() then return WinApi.fileExists(path) end
  local f = io.open(path, "rb")
  if not f then return false end
  f:close()
  return true
end

local function bundledPath()
  local WinApi = require("src.core.WinApi")
  local modulePath = WinApi.modulePath()
  local base = modulePath and WinApi.dirOf(modulePath)
  if not base then return nil end
  local candidate = base .. "\\eidos\\eidos.exe"
  return isFile(candidate) and candidate or nil
end

function NativeDS.executablePath()
  local configured = savePath()
  if configured and isFile(configured) then return configured end
  return bundledPath()
end

function NativeDS.isBundled()
  return bundledPath() ~= nil
end

function NativeDS.usingBundled()
  local bundled = bundledPath()
  local selected = NativeDS.executablePath()
  local function norm(p) return p:gsub("/", "\\"):lower() end
  return bundled ~= nil and selected ~= nil and norm(bundled) == norm(selected)
end

function NativeDS.useBundled()
  if not bundledPath() then return nil, "The bundled engine is missing." end
  local fs = love and love.filesystem
  if not (fs and fs.write) then return nil, "Cannot access G1R settings." end
  if not savePath() then return true end
  local ok, result = pcall(fs.write, CONFIG_FILE, "")
  if not ok or not result then return nil, "Could not clear the Eidos override." end
  return true
end

function NativeDS.isConfigured()
  local path = NativeDS.executablePath()
  return path ~= nil and isFile(path)
end

-- Store an explicit executable for development/testing overrides. Release
-- builds automatically discover the checksum-verified bundled Eidos copy.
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

  local executable = NativeDS.executablePath()
  if not executable or not isFile(executable) then
    return nil, "The bundled Eidos engine is missing. Reinstall G1R or select a valid eidos.exe."
  end

  local layout = NativeDS.LAYOUTS[options.layout or "remaster"]
  local window = NativeDS.WINDOWS[options.window or "game"]
  if not layout or not window then return nil, "Invalid Eidos display setting." end

  local WinApi = require("src.core.WinApi")
  if not WinApi.available() then
    return nil, "G1R could not access the Windows process launcher."
  end

  if NativeDS.usingBundled() then
    local ok, reason = require("src.core.NativeDSMod").provision(WinApi.dirOf(executable), WinApi)
    if not ok then return nil, reason end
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
