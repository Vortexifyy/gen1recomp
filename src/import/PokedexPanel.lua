-- Shared National Dex collection for every game in the launcher.
-- Collection data is stored separately from cartridge save slots.
local Kit = require("src.ui.kit.Kit")
local Theme = require("src.ui.kit.Theme")
local Fetch = require("src.net.Fetch")
local Collection = require("src.import.PokedexCollection")

local PokedexPanel = {}
local PAL = Theme.PAL
local DATA_PATH = "pokedex_collection.txt"
local SPECIES_URL = "https://pokeapi.co/api/v2/pokemon?limit=1025&offset=0"
local SPRITE_ROOT = "pokedex_sprites"

local function state(imp)
  if imp._pokedexState then return imp._pokedexState end
  local inventoryPath = Collection.lastInventoryPath()
  local s = {
    species = {}, byId = {}, selected = 1, query = "", generation = 0,
    loaded = false, loading = false, error = nil,
    collection = Collection.load(), collectionRevision = Collection.revision(),
    importOpen = inventoryPath ~= "", inventoryPath = inventoryPath, importNotice = nil,
    spriteJobs = {}, sprites = {}, speciesJob = nil,
  }
  imp._pokedexState = s
  return s
end

local function titleName(name)
  return (name or "Unknown"):gsub("(%a)([%w%-]*)", function(a, b)
    return a:upper() .. b
  end):gsub("%-", " ")
end

local function loadSpecies(s)
  if s.loaded or s.loading then return end
  s.loading = true
  s.speciesJob = Fetch.get(SPECIES_URL, { userAgent = "G1R-Deluxe-Pokedex", maxSeconds = 25 })
end

local function pumpSpecies(s)
  if not s.speciesJob then return end
  local result = Fetch.poll(s.speciesJob)
  if result.status == "pending" then return end
  Fetch.release(s.speciesJob)
  s.speciesJob = nil
  s.loading = false
  if result.status ~= "ok" or type(result.body) ~= "string" then
    s.error = "Could not load the National Dex. Check your internet connection."
    return
  end
  local found = {}
  for name, id in result.body:gmatch('"name"%s*:%s*"([^"]+)"%s*,%s*"url"%s*:%s*"[^"]+/(%d+)/"') do
    id = tonumber(id)
    if id and id >= 1 and id <= 1025 then
      found[#found + 1] = { id = id, name = titleName(name), key = name }
    end
  end
  table.sort(found, function(a, b) return a.id < b.id end)
  if #found == 0 then
    s.error = "The National Dex response was empty. Try reopening this tab."
    return
  end
  s.species, s.byId, s.loaded, s.error = found, {}, true, nil
  for _, entry in ipairs(found) do s.byId[entry.id] = entry end
  if not s.byId[s.selected] then s.selected = 1 end
end

local function selected(s)
  return s.byId[s.selected]
end

local function spritePath(id, shiny)
  return SPRITE_ROOT .. "/" .. tostring(id) .. (shiny and "_shiny" or "") .. ".png"
end

local function requestSprite(s, shiny)
  local entry = selected(s)
  if not entry then return end
  local key = entry.id .. (shiny and ":shiny" or ":normal")
  local kind = shiny and "shiny" or "normal"
  s.sprites[entry.id] = s.sprites[entry.id] or {}
  if s.sprites[entry.id][kind] ~= nil then return end
  local path = spritePath(entry.id, shiny)
  if love.filesystem.getInfo(path, "file") then
    local ok, img = pcall(love.graphics.newImage, path)
    s.sprites[entry.id][kind] = ok and img or false
    return
  end
  if s.spriteJobs[key] then return end
  love.filesystem.createDirectory(SPRITE_ROOT)
  local url = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/"
    .. (shiny and "shiny/" or "") .. tostring(entry.id) .. ".png"
  s.spriteJobs[key] = { job = Fetch.download(url, path,
    { userAgent = "G1R-Deluxe-Pokedex", maxSeconds = 20 }), id = entry.id, shiny = shiny }
end

local function pumpSprite(s)
  for key, pending in pairs(s.spriteJobs) do
    local result = Fetch.poll(pending.job)
    if result.status ~= "pending" then
      Fetch.release(pending.job)
      s.spriteJobs[key] = nil
      if result.status == "ok" then
        local path = spritePath(pending.id, pending.shiny)
        local ok, img = pcall(love.graphics.newImage, path)
        s.sprites[pending.id] = s.sprites[pending.id] or {}
        s.sprites[pending.id][pending.shiny and "shiny" or "normal"] = ok and img or false
      else
        s.sprites[pending.id] = s.sprites[pending.id] or {}
        s.sprites[pending.id][pending.shiny and "shiny" or "normal"] = false
      end
    end
  end
end

local function changeSelection(s, id)
  if not s.byId[id] then return end
  s.selected, s.homeNotice = id, nil
end

local GENERATION_RANGES = {
  [1] = { 1, 151 }, [2] = { 152, 251 }, [3] = { 252, 386 },
  [4] = { 387, 493 }, [5] = { 494, 649 }, [6] = { 650, 721 },
  [7] = { 722, 809 }, [8] = { 810, 905 }, [9] = { 906, 1025 },
}

local function filtered(s)
  local out = {}
  local q = (s.query or ""):lower()
  local range = GENERATION_RANGES[s.generation]
  for _, entry in ipairs(s.species) do
    local matchesSearch = q == "" or entry.name:lower():find(q, 1, true)
      or tostring(entry.id):find(q, 1, true)
    local matchesGeneration = not range or (entry.id >= range[1] and entry.id <= range[2])
    if matchesSearch and matchesGeneration then out[#out + 1] = entry end
  end
  return out
end

local function progress(s, shinyOnly)
  local n = 0
  for _, entry in ipairs(s.species) do
    local c = s.collection[entry.id]
    if c and (not shinyOnly or c.shiny) then n = n + 1 end
  end
  return n
end

local function updateCaught(s, shinyTab)
  local entry = s.collection[s.selected]
  if shinyTab then
    if entry and entry.shiny then
      Collection.unmarkCaught(s.selected, true)
    else
      Collection.markCaught(s.selected, true)
    end
  elseif entry and entry.caught then
    Collection.unmarkCaught(s.selected, false)
  else
    Collection.markCaught(s.selected, false)
  end
  s.collection = Collection.load()
  s.collectionRevision = Collection.revision()
end

local function importInventory(s)
  local path = (s.inventoryPath or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if path == "" then
    s.importNotice = { ok = false, text = "Enter the path to your scanner inventory JSON." }
    return
  end
  local file, openError = require("src.core.SaveData").openNative(path, "rb")
  if not file then
    s.importNotice = { ok = false, text = "Could not open that inventory file: " .. tostring(openError) }
    return
  end
  local size = file:seek("end")
  if not size or size > 4 * 1024 * 1024 then
    file:close()
    s.importNotice = { ok = false, text = "The inventory file is empty or larger than 4 MB." }
    return
  end
  file:seek("set", 0)
  local body = file:read("*a")
  file:close()
  local inventory, decodeError = require("src.link.Json").decode(body, 4 * 1024 * 1024)
  if type(inventory) ~= "table" then
    s.importNotice = { ok = false, text = "Could not read the scanner JSON: " .. tostring(decodeError) }
    return
  end
  local ok, countOrError, pathNotice = Collection.importInventory(inventory, path)
  if not ok then
    s.importNotice = { ok = false, text = tostring(countOrError) }
    return
  end
  s.collection = Collection.load()
  s.collectionRevision = Collection.revision()
  s.inventoryPath = path
  s.importNotice = { ok = true,
    text = pathNotice or ("Imported %d scanned Pokémon. Path remembered."):format(countOrError) }
end

function PokedexPanel.draw(imp, x, y, w, h, m)
  local s = state(imp)
  local LV = require("src.import.LauncherView")
  local revision = Collection.revision()
  if s.collectionRevision ~= revision then
    s.collection = Collection.load()
    s.collectionRevision = revision
    s.sprites = s.sprites or {}
  end
  loadSpecies(s)
  pumpSpecies(s)
  pumpSprite(s)
  local top, gap = y, math.floor(10 * m.s)
  local count, shinyCount = progress(s, false), progress(s, true)
  local total = #s.species > 0 and #s.species or 1025
  Kit.textBold("button", "NATIONAL POKÉDEX", x, y, PAL.heading)
  Kit.textRight("small", ("%d caught  |  %d shiny  |  %d Home"):format(count, shinyCount, Collection.homeCount()), x + w, y + 2 * m.s, PAL.muted)
  y = y + Kit.textHeight("button") + gap

  local importH = math.max(Kit.tapMin(), 28 * m.s)
  if Kit.button(x, y, w, importH,
      s.importOpen and "Close inventory import" or "Import save scan JSON", {
        id = "pokedex-import-toggle", face = "tab", font = "small",
        active = s.importOpen,
      }) then
    s.importOpen = not s.importOpen
    s.importNotice = nil
  end
  y = y + importH + gap
  if s.importOpen then
    local rowH = math.max(Kit.tapMin(), 34 * m.s)
    local importButtonW = math.min(112 * m.s, w * 0.32)
    s.inventoryPath = Kit.textfield("pokedex-inventory-path", x, y,
      w - importButtonW - 6 * m.s, rowH, s.inventoryPath,
      "Path to pokemon-save-inventory.json")
    LV.btn(imp, x + w - importButtonW, y, importButtonW, rowH,
      "pokedex-import-inventory", "Import", {
        face = "primary", font = "small",
        action = function() importInventory(s) end,
      })
    y = y + rowH + gap
    if s.importNotice then
      Kit.textWrapped("micro", s.importNotice.text, x, y, w,
        s.importNotice.ok and PAL.green or PAL.red, 2)
      y = y + 28 * m.s
    end
  end

  local searchH = math.max(Kit.tapMin(), 34 * m.s)
  local query = Kit.textfield("pokedex-search", x, y, w, searchH,
    s.query, "Search by Pokémon name or National Dex number")
  if query ~= s.query then
    s.query = query
    s.listScroll = 0
  end
  y = y + searchH + gap

  local filterH = math.max(Kit.tapMin(), 28 * m.s)
  local filterGap = math.max(2 * m.s, 3 * m.s)
  local chipW = (w - filterGap * 9) / 10
  local generationLabels = { "All", "Gen 1", "Gen 2", "Gen 3", "Gen 4",
    "Gen 5", "Gen 6", "Gen 7", "Gen 8", "Gen 9" }
  for i, label in ipairs(generationLabels) do
    local generation = i - 1
    if Kit.chip(x + (i - 1) * (chipW + filterGap), y, chipW, filterH,
        label, s.generation == generation, PAL.blue, "pokedex-generation-" .. generation) then
      s.generation = generation
      s.listScroll = 0
      local matches = filtered(s)
      local selectedStillVisible = false
      for _, entry in ipairs(matches) do
        if entry.id == s.selected then selectedStillVisible = true; break end
      end
      if not selectedStillVisible and matches[1] then changeSelection(s, matches[1].id) end
    end
  end
  y = y + filterH + gap

  if s.error then
    Kit.textWrapped("small", s.error, x, y, w, PAL.red, 3)
    return y - top + 60 * m.s
  end
  if not s.loaded then
    Kit.text("small", s.loading and "Loading all 1,025 Pokémon..." or "Connecting to the National Dex...", x, y, PAL.muted)
    return y - top + 70 * m.s
  end

  local rows = filtered(s)
  local current = selected(s)
  if not current then changeSelection(s, 1); current = selected(s) end
  local detailW = math.min(math.max(w * 0.43, 220 * m.s), 360 * m.s)
  if w < 520 * m.s then detailW = math.floor(w * 0.40) end
  local colGap = gap
  local listW = w - detailW - colGap
  if listW < 150 * m.s then
    detailW = math.max(130 * m.s, w * 0.36)
    listW = w - detailW - colGap
  end
  local listX, detailX = x, x + listW + colGap
  local bodyH = math.max(120 * m.s, h - (y - top))
  local rowH = math.max(Kit.tapMin(), 34 * m.s)
  local rowGap = math.max(2 * m.s, 3 * m.s)
  local contentH = #rows * (rowH + rowGap)
  local maxAt = Kit.scrollExtent(math.max(0, contentH - rowGap), bodyH)
  s.listScroll = Kit.scrollInput(s.listScroll or 0, maxAt, listX, y, listW, bodyH)
  Kit.card(listX, y, listW, bodyH, "muted")
  Kit.card(detailX, y, detailW, bodyH, "selected")
  local listTop = Kit.scrollBegin(listX, y, listW, bodyH, s.listScroll, maxAt)
  local visibleFirst = math.max(1, math.floor(s.listScroll / (rowH + rowGap)) + 1)
  local visibleLast = math.min(#rows, math.ceil((s.listScroll + bodyH) / (rowH + rowGap)))
  for i = visibleFirst, visibleLast do
    local entry = rows[i]
    local yy = listTop + (i - 1) * (rowH + rowGap)
    local active = entry.id == s.selected
    local c = s.collection[entry.id]
    local marker = c and c.shiny and " ★" or (c and c.caught and " ✓" or "")
    local labelText = ("#%04d  %s%s"):format(entry.id, entry.name, marker)
    local clicked = Kit.button(listX + 5 * m.s, yy, listW - 10 * m.s, rowH, labelText, {
      id = "pokedex-result-" .. tostring(entry.id), face = "tab", font = "small", active = active,
    })
    if clicked then
      LV.queueAction(imp, "pokedex-select-" .. entry.id, function()
        changeSelection(s, entry.id)
        s.listScroll = math.max(0, (i - 1) * (rowH + rowGap) - bodyH * 0.35)
      end)
    end
  end
  Kit.scrollEnd(listX, y, listW, bodyH, s.listScroll, maxAt, PAL.surface)

  local caught = s.collection[s.selected] and s.collection[s.selected].caught or false
  local shinyCaught = s.collection[s.selected] and s.collection[s.selected].shiny or false
  if current then
    requestSprite(s, false)
    requestSprite(s, true)
  end
  local pair = s.sprites[s.selected] or {}
  local normalSprite, shinySprite = pair.normal, pair.shiny
  local titleY = y + 10 * m.s
  Kit.textCenterBold("small", current and ("#%04d  %s"):format(current.id, current.name) or "Pokémon",
    detailX + 5 * m.s, titleY, detailW - 10 * m.s, PAL.heading)
  -- Both previews stay fixed in the detail card while only the species list scrolls.
  local spriteAreaY = titleY + 28 * m.s
  local spriteAreaH = math.min(150 * m.s, math.max(40 * m.s, bodyH - 112 * m.s))
  local spriteSize = math.min(spriteAreaH - 8 * m.s, (detailW - 36 * m.s) / 2, 112 * m.s)
  local centerY = spriteAreaY + spriteAreaH / 2
  local centers = { detailX + detailW * 0.28, detailX + detailW * 0.72 }
  local sprites = { normalSprite, shinySprite }
  local labels = { "NORMAL", "SHINY" }
  local visible = { caught, shinyCaught }
  for i = 1, 2 do
    local img = sprites[i]
    if img and img ~= false then
      local iw, ih = img:getDimensions()
      local scale = math.min(spriteSize / iw, spriteSize / ih)
      love.graphics.setColor(1, 1, 1, visible[i] and 1 or 0.10)
      love.graphics.draw(img, centers[i] - iw * scale / 2, centerY - ih * scale / 2, 0, scale, scale)
      love.graphics.setColor(1, 1, 1, 1)
    else
      Kit.textCenter("micro", "Loading...", centers[i] - spriteSize / 2,
        centerY - 5 * m.s, spriteSize, PAL.muted)
    end
    Kit.textCenter("micro", labels[i], centers[i] - spriteSize / 2,
      spriteAreaY + spriteAreaH + 2 * m.s, spriteSize, PAL.muted)
  end
  local buttonY = y + bodyH - m.btnH - 8 * m.s
  local buttonGap = 6 * m.s
  local buttonW = (detailW - 20 * m.s - buttonGap) / 2
  local locations = s.collection[s.selected] and s.collection[s.selected].locations or {}
  LV.btn(imp, detailX + 8 * m.s, buttonY, buttonW, m.btnH,
    "pokedex-caught", caught and "Unmark caught" or "Mark caught", {
      face = "primary", font = "small", active = caught,
      action = function() updateCaught(s, false) end,
    })
  LV.btn(imp, detailX + 8 * m.s + buttonW + buttonGap, buttonY, buttonW, m.btnH,
    "pokedex-shiny", shinyCaught and "Unmark shiny" or "Mark shiny", {
      face = "primary", font = "small", active = shinyCaught,
      action = function() updateCaught(s, true) end,
    })
  if #locations > 0 then
    local labels = {}
    for _, record in ipairs(locations) do
      local origin = record.origin or {}
      local loc = record.location or {}
      local where = loc.kind == "party"
        and ("Party slot " .. tostring(loc.slot or "?"))
        or ("Box " .. tostring(loc.box or "?") .. ", slot " .. tostring(loc.slot or "?"))
      labels[#labels + 1] = tostring(origin.title or "External save") .. " · " .. where
    end
    for _, entry in ipairs(Collection.homeLocations(s.selected)) do
      labels[#labels + 1] = "Home Box " .. entry.box .. ", slot " .. entry.slot
    end
    local homeButtonY = buttonY - m.btnH - 5 * m.s
    Kit.textWrapped("micro", "Locations: " .. table.concat(labels, "; "),
      detailX + 8 * m.s, homeButtonY - 32 * m.s, detailW - 16 * m.s, PAL.muted, 2)
    local label = s.homeNotice or ("Copy %d to Home"):format(#locations)
    LV.btn(imp, detailX + 8 * m.s, homeButtonY, detailW - 16 * m.s, m.btnH,
      "pokedex-copy-home", label, {
        face = "primary", font = "small",
        action = function()
          local ok, added, already, skipped, total = Collection.copyExternalToHome(s.selected)
          if ok then
            s.homeNotice = ("Home: %d added, %d already there, %d total"):format(added, already, total)
            s.collection = Collection.load()
            s.collectionRevision = Collection.revision()
          else
            s.homeNotice = tostring(added)
          end
        end,
      })
  end
  Kit.text("micro", (#rows .. (s.query ~= "" and " search results" or " Pokémon in National Dex")),
    listX + 4 * m.s, y + bodyH + 4 * m.s, PAL.muted)
  return y - top + bodyH + 24 * m.s
end

function PokedexPanel.textinput(imp, text)
  if Kit.focus ~= "pokedex-search" and Kit.focus ~= "pokedex-inventory-path" then return false end
  Kit.textinput(text)
  return true
end

function PokedexPanel.keypressed(imp, key)
  if Kit.focus ~= "pokedex-search" and Kit.focus ~= "pokedex-inventory-path" then return false end
  Kit.keypressed(key)
  return true
end

return PokedexPanel
