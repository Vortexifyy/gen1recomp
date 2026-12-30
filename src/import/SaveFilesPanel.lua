-- Mainline save links and adapter scans. Game files remain outside G1R.
local Kit = require("src.ui.kit.Kit")
local Theme = require("src.ui.kit.Theme")
local Strings = require("src.core.Strings")
local SaveFiles = require("src.core.SaveFiles")
local HostPicker = require("src.core.HostPicker")
local View = require("src.import.LauncherView")

local Panel = {}
local PAL = Theme.PAL

local function pickCommands(title)
  local script = table.concat({
    HostPicker.WIN_OPEN_DIALOG,
    "$d.Title='Select the save file for " .. title:gsub("'", "''") .. "';",
    "$d.Filter='Save files (*.*)|*.*';",
    HostPicker.WIN_SHOW,
    "[Console]::OutputEncoding=[Text.Encoding]::UTF8;",
    "[Console]::Write($d.FileName)}",
  })
  return { 'powershell -NoProfile -STA -Command "' .. script .. '"' }
end

local function text(x, y, value, color, font)
  Kit.text(font or "body", Strings(value), x, y, color or PAL.text)
end

local function shownPath(path, chars)
  if not path or path == "" then return "No save file selected" end
  if #path <= chars then return path end
  return "…" .. path:sub(-(chars - 1))
end

function Panel.draw(imp, x, y, w, h, m)
  local startY = y
  local scale = m.s or 1
  local gap = math.floor(7 * scale)
  local btnH = math.min(m.btnH or math.floor(40 * scale), math.floor(38 * scale))
  local rowH = math.floor(82 * scale)

  local platformName = imp.tab == "ds" and "DS" or imp.tab == "3ds" and "3DS" or "Switch"
  text(x, y, platformName .. " SAVE FILES", PAL.heading, "heading")
  y = y + math.floor(30 * scale)
  text(x, y, "Link a save file for each game. Scan supported saves, then use Boxes to move Pokémon.", PAL.muted)
  y = y + math.floor(23 * scale)
  text(x, y, "G1R stores the paths; your game saves stay in their original folders.", PAL.muted, "small")
  y = y + math.floor(28 * scale)

  if imp._saveFilesPicker then
    local state, output, err = HostPicker.poll(imp._saveFilesPicker)
    if state == "done" then
      local gameId = imp._saveFilesPickerGame
      imp._saveFilesPicker, imp._saveFilesPickerGame = nil, nil
      output = tostring(output or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if output ~= "" then
        local ok, why = SaveFiles.setPath(gameId, output)
        if ok then
          local game = SaveFiles.get(gameId)
          if game and game.adapter then
            local scanned, count = SaveFiles.scan(gameId)
            if scanned then imp._boxState = nil end
            imp._saveFilesNotice = scanned
              and (("%s linked and scanned: %d Pokémon found."):format(game.name, count or 0))
              or ("File linked, but scan failed: " .. tostring(count))
          else
            imp._saveFilesNotice = "Save file linked. Direct scanning is not available for this game yet."
          end
        else
          imp._saveFilesNotice = tostring(why)
        end
      elseif err then
        imp._saveFilesNotice = "File picker failed: " .. tostring(err)
      else
        imp._saveFilesNotice = nil
      end
    end
  end
  if imp._saveFilesNotice then
    text(x, y, imp._saveFilesNotice, PAL.green, "small")
    y = y + math.floor(22 * scale)
  end

  for _, game in ipairs(SaveFiles.GAMES) do
    local isPlatformGame = (imp.tab == "ds" and game.generation >= 4 and game.generation <= 5)
      or (imp.tab == "3ds" and game.generation >= 6 and game.generation <= 7
        and game.id ~= "letsgo_pikachu" and game.id ~= "letsgo_eevee")
      or (imp.tab == "switch" and (game.generation >= 8
        or game.id == "letsgo_pikachu" or game.id == "letsgo_eevee"))
    if isPlatformGame then
    local _, path = SaveFiles.get(game.id)
    Theme.card(x, y, w, rowH)
    local clearW = path and math.floor(62 * scale) or 0
    local scanW = path and game.adapter and math.floor(98 * scale) or 0
    local importW = path and game.native and math.floor(98 * scale) or 0
    local writeW = path and game.native and math.floor(98 * scale) or 0
    local chooseW = math.floor(112 * scale)
    local right = x + w - math.floor(8 * scale)
    local clearX = right - clearW
    local scanX = clearX - (clearW > 0 and gap or 0) - scanW
    local writeX = scanX - (scanW > 0 and gap or 0) - writeW
    local importX = writeX - (writeW > 0 and gap or 0) - importW
    local chooseX = importX - (importW > 0 and gap or 0) - chooseW
    if not path then chooseX = right - chooseW end
    local textW = math.max(64, chooseX - x - math.floor(18 * scale))
    text(x + math.floor(10 * scale), y + math.floor(10 * scale), game.name, PAL.heading, "body")
    text(x + math.floor(10 * scale), y + math.floor(43 * scale),
      shownPath(path, math.max(12, math.floor(textW / (7 * scale)))),
      path and PAL.text or PAL.muted, "small")
    local hint = game.adapter and "Direct scan and Box transfer supported"
      or game.native and "Gen 1-3 import and backed-up write-back supported"
      or "Linked path saved; direct transfer adapter not available yet"
    text(x + math.floor(10 * scale), y + math.floor(64 * scale), hint, PAL.muted, "micro")

    View.btn(imp, chooseX, y + math.floor((rowH - btnH) / 2), chooseW, btnH,
      "save-file-choose-" .. game.id, path and "Change file" or "Choose file", {
        kind = "accent", font = "small",
        action = function()
          local id = HostPicker.start(pickCommands(game.name))
          if id then
            imp._saveFilesPicker, imp._saveFilesPickerGame = id, game.id
            imp._saveFilesNotice = "Waiting for the file picker..."
          else
            imp._saveFilesNotice = "Could not open the file picker."
          end
        end,
      })

    if game.adapter and path then
      View.btn(imp, scanX, y + math.floor((rowH - btnH) / 2), scanW, btnH,
        "save-file-scan-" .. game.id, "Scan", {
          kind = "accent", font = "small",
          action = function()
            local ok, result = SaveFiles.scan(game.id)
            if ok then imp._boxState = nil end
            imp._saveFilesNotice = ok
              and (("%s scan complete: %d Pokémon listed. Open Boxes to move them."):format(game.name, result or 0))
              or tostring(result)
          end,
        })
    end

    if game.native and path then
      View.btn(imp, importX, y + math.floor((rowH - btnH) / 2), importW, btnH,
        "save-file-import-" .. game.id,
        imp._saveFilesConfirmImport == game.id and "Confirm import" or "Import", {
          kind = "accent", font = "small",
          action = function()
            local confirm = imp._saveFilesConfirmImport == game.id
            local ok, result, detail = require("src.import.SaveFileIO")
              .importToSlot(path, game.id, confirm)
            if ok then
              imp._saveFilesConfirmImport = nil
              imp._saveFilesNotice = game.name .. " imported into a G1R save slot. Open Boxes to move Pokémon."
            elseif detail and detail.needsConfirm then
              imp._saveFilesConfirmImport = game.id
              imp._saveFilesNotice = "Confirm import to discard the extra save footer; a G1R slot will be created."
            else
              imp._saveFilesConfirmImport = nil
              imp._saveFilesNotice = tostring(result or "The save could not be imported.")
            end
          end,
        })
    end

    if game.native and path then
      View.btn(imp, writeX, y + math.floor((rowH - btnH) / 2), writeW, btnH,
        "save-file-write-" .. game.id, "Write back", {
          kind = "accent", font = "micro",
          action = function()
            local ok, result, note, backup = require("src.import.SaveFileIO")
              .exportActiveSlotToPath(game.id, path)
            if ok then
              imp._saveFilesNotice = "Active " .. game.name .. " save written back. Backup: " .. tostring(backup)
            else
              imp._saveFilesNotice = tostring(result or "Could not write back to the linked save.")
            end
          end,
        })
    end

    if path then
      View.btn(imp, clearX, y + math.floor((rowH - btnH) / 2), clearW, btnH,
        "save-file-clear-" .. game.id, "Clear", {
          kind = "ghost", font = "micro",
          action = function()
            local ok, why = SaveFiles.setPath(game.id, "")
            imp._saveFilesNotice = ok and (game.name .. " link cleared.") or tostring(why)
          end,
        })
    end
    y = y + rowH + math.floor(6 * scale)
    end
  end
  return y - startY
end

return Panel
