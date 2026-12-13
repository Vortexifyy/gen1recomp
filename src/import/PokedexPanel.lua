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
    species = {}, byId = {}, selected = 1, query = "",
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

local function filtered(s)
  local out = {}
  local q = (s.query or ""):lower()
  for _, entry in ipairs(s.species) do
    if q == "" or entry.name:lower():find(q, 1, true)
        or tostring(entry.id):find(q, 1, true) then
      out[#out + 1] = entry
    end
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
  local query = Kit.textfield("pokedex-search", x, y, w, math.max(Kit.tapMin(), 34 * m.s),
    s.query, "Search by Pokémon name or National Dex number")
  if query ~= s.query then s.query = query end
  y = y + math.max(Kit.tapMin(), 34 * m.s) + gap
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
  local caught = s.collection[s.selected] and s.collection[s.selected].caught or false
  local shinyCaught = s.collection[s.selected] and s.collection[s.selected].shiny or false
  local cardH = math.min(math.max(240 * m.s, h * 0.48), 340 * m.s)
  local cardY = y
  Kit.card(x, cardY, w, cardH, "selected")
  local spriteShiny = shinyTab
  local expected = current and (current.id .. (spriteShiny and ":shiny" or ":normal"))
  if current and s.spriteFor ~= expected then requestSprite(s, spriteShiny) end
  local spriteSize = math.min(cardH - 48 * m.s, w * 0.42, 230 * m.s)
  if s.sprite then
    local iw, ih = s.sprite:getDimensions()
    local scale = math.min(spriteSize / iw, spriteSize / ih)
    local alpha = (shinyTab and shinyCaught or caught) and 1 or 0.10
    love.graphics.setColor(1, 1, 1, alpha)
    love.graphics.draw(s.sprite, x + (w - iw * scale) / 2, cardY + 12 * m.s, 0, scale, scale)
    love.graphics.setColor(1, 1, 1, 1)
  elseif s.spriteJob then
    Kit.textCenter("small", "Loading sprite...", x, cardY + cardH * 0.42, w, PAL.muted)
  else
    Kit.textCenter("small", "Sprite unavailable", x, cardY + cardH * 0.42, w, PAL.muted)
  end
  local label = current and ("#%04d  %s"):format(current.id, current.name) or "Pokémon"
  Kit.textCenterBold("button", label, x, cardY + cardH - 32 * m.s, w, PAL.heading)
  y = cardY + cardH + gap
  local navW = math.min(110 * m.s, (w - 2 * gap) / 3)
  local centerW = w - 2 * navW - 2 * gap
  local LV = require("src.import.LauncherView")
  LV.btn(imp, x, y, navW, m.btnH, "pokedex-prev", "Previous", {
    face = "tab", font = "small", icon = "chevron-left",
    action = function() changeSelection(s, math.max(1, s.selected - 1)) end,
  })
  LV.btn(imp, x + navW + gap, y, centerW, m.btnH, "pokedex-caught",
    shinyTab and (shinyCaught and "Remove shiny mark" or "Mark shiny caught")
      or (caught and "Caught" or "Mark caught"), {
      face = "primary", font = "small", active = shinyTab and shinyCaught or caught,
      action = function() markCaught(s, shinyTab) end,
    })
  LV.btn(imp, x + navW + gap + centerW + gap, y, navW, m.btnH, "pokedex-next", "Next", {
    face = "tab", font = "small", icon = "chevron-right",
    action = function() changeSelection(s, math.min(1025, s.selected + 1)) end,
  })
  y = y + m.btnH + gap
  Kit.text("micro", ("%d matching Pokémon"):format(#rows), x, y, PAL.muted)
  local show = math.min(#rows, 6)
  local rowH = math.max(Kit.tapMin(), 28 * m.s)
  y = y + Kit.textHeight("micro") + 4 * m.s
  for i = 1, show do
    local entry = rows[i]
    local yy = y + (i - 1) * (rowH + 3 * m.s)
    local active = entry.id == s.selected
    local labelText = ("#%04d  %s"):format(entry.id, entry.name)
    local clicked = Kit.button(x, yy, w, rowH, labelText, {
      id = "pokedex-result-" .. tostring(entry.id), face = "tab", font = "small", active = active,
    })
    if clicked then LV.queueAction(imp, "pokedex-select-" .. entry.id, function() changeSelection(s, entry.id) end) end
  end
  return y - top + show * (rowH + 3 * m.s)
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
