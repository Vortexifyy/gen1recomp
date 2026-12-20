-- Native Black/White launcher panel. Eidos remains a separate native process
-- and owns its ROM extraction, game window, profiles, and save files.

local Kit = require("src.ui.kit.Kit")
local Theme = require("src.ui.kit.Theme")
local Strings = require("src.core.Strings")
local NativeDS = require("src.core.NativeDS")
local HostPicker = require("src.core.HostPicker")
local View = require("src.import.LauncherView")

local Panel = {}
local PAL = Theme.PAL

local function pickCommands()
  local script = table.concat({
    HostPicker.WIN_OPEN_DIALOG,
    "$d.Title='Locate Eidos v" .. NativeDS.EIDOS_VERSION .. " (eidos.exe)';",
    "$d.Filter='Eidos executable (eidos.exe)|eidos.exe|Executable (*.exe)|*.exe';",
    HostPicker.WIN_SHOW,
    "[Console]::OutputEncoding=[Text.Encoding]::UTF8;",
    "[Console]::Write($d.FileName)}",
  })
  return { 'powershell -NoProfile -STA -Command "' .. script .. '"' }
end

local function text(x, y, value, color, font)
  Kit.text(font or "body", Strings(value), x, y, color or PAL.text)
end

function Panel.draw(imp, x, y, w, h, m)
  local scale = m.s or 1
  local gap = math.floor(12 * scale)
  local btnH = m.btnH or math.floor(42 * scale)
  local rowY = y

  Theme.card(x, rowY, w, math.floor(126 * scale))
  text(x + gap, rowY + gap, "POKÉMON BLACK & WHITE", PAL.heading, "heading")
  text(x + gap, rowY + gap + math.floor(30 * scale),
    "Native PC recompilation powered by Project Holon Eidos.", PAL.muted)
  text(x + gap, rowY + gap + math.floor(54 * scale),
    "Not a Nintendo DS emulator. Your own supported .nds ROM is required.", PAL.muted)
  text(x + gap, rowY + gap + math.floor(76 * scale),
    "Eidos version: v" .. NativeDS.EIDOS_VERSION, PAL.muted, "small")
  rowY = rowY + math.floor(126 * scale) + gap

  local bundled = NativeDS.isBundled()
  local configured = NativeDS.isConfigured()
  local usingBundled = NativeDS.usingBundled()
  local status = usingBundled and "Bundled Eidos v" .. NativeDS.EIDOS_VERSION .. " · 1/512 shiny odds."
    or (configured and "External Eidos executable configured." or "Bundled Eidos engine not found.")
  text(x, rowY, status, configured and PAL.green or PAL.yellow, "body")
  rowY = rowY + math.floor(28 * scale)

  View.btn(imp, x, rowY, math.min(w, math.floor(300 * scale)), btnH,
    "native-ds-locate", bundled and "Choose a different Eidos copy" or (configured and "Change Eidos location" or "Locate eidos.exe"), {
      kind = "accent",
      action = function()
        local id = HostPicker.start(pickCommands())
        if id then
          imp._nativeDsPicker = id
          imp._nativeDsNotice = "Choose eidos.exe to override the bundled engine."
        else
          imp._nativeDsNotice = "Could not open the Windows file picker."
        end
      end,
    })
  rowY = rowY + btnH + gap

  if bundled and not usingBundled then
    View.btn(imp, x, rowY, math.min(w, math.floor(300 * scale)), btnH,
      "native-ds-use-bundled", "Use bundled Eidos (1/512)", {
        kind = "accent",
        action = function()
          local ok, reason = NativeDS.useBundled()
          imp._nativeDsNotice = ok and "Bundled Eidos selected." or tostring(reason)
        end,
      })
    rowY = rowY + btnH + gap
  end

  if imp._nativeDsPicker then
    local state, output, err = HostPicker.poll(imp._nativeDsPicker)
    if state == "done" then
      imp._nativeDsPicker = nil
      output = tostring(output or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if output ~= "" then
        local ok, reason = NativeDS.configure(output)
        imp._nativeDsNotice = ok and "Eidos location saved." or tostring(reason)
      elseif err then
        imp._nativeDsNotice = "File picker failed: " .. tostring(err)
      else
        imp._nativeDsNotice = "No executable selected."
      end
    else
      imp._nativeDsNotice = "Waiting for the file picker..."
    end
  end
  if imp._nativeDsNotice then
    text(x, rowY, imp._nativeDsNotice, PAL.muted, "small")
    rowY = rowY + math.floor(24 * scale)
  end

  text(x, rowY, "DISPLAY OPTIONS", PAL.heading, "heading")
  rowY = rowY + math.floor(30 * scale)
  imp._nativeDsOptions = imp._nativeDsOptions or { layout = "remaster", window = "game" }
  local opts = imp._nativeDsOptions
  local layoutLabels = { remaster = "Remaster (one screen)", classic = "Classic (two screens)", game = "Game's option" }
  local layoutOrder = { "remaster", "classic", "game" }
  local windowLabels = { game = "Game's option", windowed = "Windowed", fullscreen = "Fullscreen", borderless = "Borderless" }
  local windowOrder = { "game", "windowed", "fullscreen", "borderless" }
  local half = math.floor((w - gap) / 2)
  View.btn(imp, x, rowY, half, btnH, "native-ds-layout",
    "Layout: " .. layoutLabels[opts.layout], {
      kind = "accent", font = "small",
      action = function()
        local at = 1
        for i, v in ipairs(layoutOrder) do if v == opts.layout then at = i end end
        opts.layout = layoutOrder[at % #layoutOrder + 1]
      end,
    })
  View.btn(imp, x + half + gap, rowY, w - half - gap, btnH,
    "native-ds-window", "Window: " .. windowLabels[opts.window], {
      kind = "accent", font = "small",
      action = function()
        local at = 1
        for i, v in ipairs(windowOrder) do if v == opts.window then at = i end end
        opts.window = windowOrder[at % #windowOrder + 1]
      end,
    })
  rowY = rowY + btnH + gap

  local gameW = math.floor((w - gap) / 2)
  local function launch(id)
    local ok, reason = NativeDS.launch(id, opts)
    imp._nativeDsNotice = ok and ("Starting Pokémon " .. (id == "black" and "Black" or "White") .. " in Eidos.")
      or tostring(reason)
  end
  View.btn(imp, x, rowY, gameW, btnH, "native-ds-black", "PLAY BLACK", {
    kind = "accent", action = function() launch("black") end,
  })
  View.btn(imp, x + gameW + gap, rowY, w - gameW - gap, btnH,
    "native-ds-white", "PLAY WHITE", {
      kind = "accent", action = function() launch("white") end,
    })
  rowY = rowY + btnH + gap

  text(x, rowY, "On first launch, Eidos will ask for your own supported Black or White ROM and prepare its game data.", PAL.muted, "small")
  return rowY - y + math.floor(48 * scale)
end

return Panel
