-- Shared National Dex collection for every game in the launcher.
-- Collection data is stored separately from cartridge save slots.
local Kit = require("src.ui.kit.Kit")
local Theme = require("src.ui.kit.Theme")
local Fetch = require("src.net.Fetch")

local PokedexPanel = {}
local PAL = Theme.PAL
local DATA_PATH = "pokedex_collection.txt"
local SPECIES_URL = "https://pokeapi.co/api/v2/pokemon?limit=1025&offset=0"
local SPRITE_ROOT = "pokedex_sprites"

local function state(imp)
  if imp._pokedexState then return imp._pokedexState end
  local s = {
    species = {}, byId = {}, selected = 1, query = "", generation = 0,
    loaded = false, loading = false, error = nil,
    collection = {}, spriteJob = nil, sprite = nil, spriteFor = nil,
    speciesJob = nil,
  }
  local saved = love.filesystem.read(DATA_PATH)
  if type(saved) == "string" then
    for line in saved:gmatch("[^\r\n]+") do
      local id, shiny = line:match("^(%d+),(%d+)$")
      id, shiny = tonumber(id), tonumber(shiny)
      if id and id >= 1 and id <= 1025 then
        s.collection[id] = { caught = true, shiny = shiny == 1 }
      end
    end
  end
  imp._pokedexState = s
  return s
end

local function save(s)
  local rows = {}
  for id, entry in pairs(s.collection) do
    if entry.caught or entry.shiny then
      rows[#rows + 1] = { id = id, shiny = entry.shiny and 1 or 0 }
    end
  end
  table.sort(rows, function(a, b) return a.id < b.id end)
  local out = {}
  for _, row in ipairs(rows) do out[#out + 1] = row.id .. "," .. row.shiny end
  love.filesystem.write(DATA_PATH, table.concat(out, "\n"))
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
  local path = spritePath(entry.id, shiny)
  if love.filesystem.getInfo(path, "file") then
    local ok, img = pcall(love.graphics.newImage, path)
    s.sprite = ok and img or nil
    s.spriteFor = entry.id .. (shiny and ":shiny" or ":normal")
    return
  end
  if s.spriteJob then Fetch.cancel(s.spriteJob); Fetch.release(s.spriteJob); s.spriteJob = nil end
  love.filesystem.createDirectory(SPRITE_ROOT)
  local url = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/"
    .. (shiny and "shiny/" or "") .. tostring(entry.id) .. ".png"
  s.spriteJob = Fetch.download(url, path, { userAgent = "G1R-Deluxe-Pokedex", maxSeconds = 20 })
  s.spriteFor = entry.id .. (shiny and ":shiny" or ":normal")
  s.sprite = nil
end

local function pumpSprite(s)
  if not s.spriteJob then return end
  local result = Fetch.poll(s.spriteJob)
  if result.status == "pending" then return end
  Fetch.release(s.spriteJob)
  s.spriteJob = nil
  if result.status == "ok" then
    local path = s.spriteFor and s.spriteFor:match("^(%d+)")
    local shiny = s.spriteFor and s.spriteFor:find(":shiny", 1, true) ~= nil
    local file = path and spritePath(tonumber(path), shiny)
    if file then
      local ok, img = pcall(love.graphics.newImage, file)
      s.sprite = ok and img or nil
    end
  end
end

local function changeSelection(s, id)
  if not s.byId[id] then return end
  s.selected = id
  s.sprite, s.spriteFor = nil, nil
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

local function markCaught(s, shiny)
  local c = s.collection[s.selected] or { caught = false, shiny = false }
  c.caught = true
  if shiny then c.shiny = not c.shiny end
  if not c.shiny and not c.caught then s.collection[s.selected] = nil
  else s.collection[s.selected] = c end
  save(s)
  s.sprite, s.spriteFor = nil, nil
end

function PokedexPanel.draw(imp, x, y, w, h, m)
  local s = state(imp)
  loadSpecies(s)
  pumpSpecies(s)
  pumpSprite(s)
  local top, gap = y, math.floor(10 * m.s)
  local shinyTab = imp.tab == "shinydex"
  local count = progress(s, shinyTab)
  local total = #s.species > 0 and #s.species or 1025
  Kit.textBold("button", shinyTab and "SHINY POKÉDEX" or "NATIONAL POKÉDEX", x, y, PAL.heading)
  Kit.textRight("small", ("%d / %d caught"):format(count, total), x + w, y + 2 * m.s, PAL.muted)
  y = y + Kit.textHeight("button") + gap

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
        label, s.generation == generation, PAL.accent, "pokedex-generation-" .. generation) then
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
  local LV = require("src.import.LauncherView")
  for i = visibleFirst, visibleLast do
    local entry = rows[i]
    local yy = listTop + (i - 1) * (rowH + rowGap)
    local active = entry.id == s.selected
    local c = s.collection[entry.id]
    local marker = shinyTab and (c and c.shiny and " ★" or "")
      or (c and c.caught and " ✓" or "")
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
  local spriteShiny = shinyTab
  local expected = current and (current.id .. (spriteShiny and ":shiny" or ":normal"))
  if current and s.spriteFor ~= expected then requestSprite(s, spriteShiny) end
  local titleY = y + 10 * m.s
  Kit.textCenterBold("small", current and ("#%04d  %s"):format(current.id, current.name) or "Pokémon",
    detailX + 5 * m.s, titleY, detailW - 10 * m.s, PAL.heading)
  local spriteAreaY = titleY + 24 * m.s
  local spriteAreaH = math.max(40 * m.s, bodyH - 110 * m.s)
  local spriteSize = math.min(spriteAreaH - 8 * m.s, detailW - 24 * m.s, 220 * m.s)
  if s.sprite then
    local iw, ih = s.sprite:getDimensions()
    local scale = math.min(spriteSize / iw, spriteSize / ih)
    local alpha = (shinyTab and shinyCaught or caught) and 1 or 0.10
    love.graphics.setColor(1, 1, 1, alpha)
    love.graphics.draw(s.sprite, detailX + (detailW - iw * scale) / 2,
      spriteAreaY + (spriteAreaH - ih * scale) / 2, 0, scale, scale)
    love.graphics.setColor(1, 1, 1, 1)
  elseif s.spriteJob then
    Kit.textCenter("micro", "Loading sprite...", detailX, spriteAreaY + spriteAreaH * 0.45, detailW, PAL.muted)
  else
    Kit.textCenter("micro", "Sprite unavailable", detailX, spriteAreaY + spriteAreaH * 0.45, detailW, PAL.muted)
  end
  local buttonY = y + bodyH - m.btnH - 8 * m.s
  LV.btn(imp, detailX + 8 * m.s, buttonY, detailW - 16 * m.s, m.btnH,
    "pokedex-caught", shinyTab and (shinyCaught and "Shiny caught ✓" or "Mark shiny")
      or (caught and "Caught ✓" or "Mark caught"), {
      face = "primary", font = "small", active = shinyTab and shinyCaught or caught,
      action = function() markCaught(s, shinyTab) end,
    })
  Kit.textCenter("micro", shinyTab and "Shiny collection" or "Pokémon collection",
    detailX, buttonY - 16 * m.s, detailW, PAL.muted)
  Kit.text("micro", (#rows .. (s.query ~= "" and " search results" or " Pokémon in National Dex")),
    listX + 4 * m.s, y + bodyH + 4 * m.s, PAL.muted)
  return y - top + bodyH + 24 * m.s
end

function PokedexPanel.textinput(imp, text)
  if Kit.focus ~= "pokedex-search" then return false end
  Kit.textinput(text)
  return true
end

function PokedexPanel.keypressed(imp, key)
  if Kit.focus ~= "pokedex-search" then return false end
  Kit.keypressed(key)
  return true
end

return PokedexPanel
