-- Launcher-wide Pokédex collection shared by all game generations.
-- This file is deliberately separate from cartridge saves.
local Collection = {}
local PATH = "pokedex_collection.txt"
local revision = 0

local function readAll()
  local entries = {}
  local raw = love.filesystem.read(PATH)
  if type(raw) == "string" then
    for line in raw:gmatch("[^\r\n]+") do
      local id, shiny = line:match("^(%d+),(%d+)$")
      id, shiny = tonumber(id), tonumber(shiny)
      if id and id >= 1 and id <= 1025 then
        entries[id] = { caught = true, shiny = shiny == 1 }
      end
    end
  end
  return entries
end

local function writeAll(entries)
  local rows = {}
  for id, entry in pairs(entries) do
    if entry.caught or entry.shiny then
      rows[#rows + 1] = { id = id, shiny = entry.shiny and 1 or 0 }
    end
  end
  table.sort(rows, function(a, b) return a.id < b.id end)
  local out = {}
  for _, row in ipairs(rows) do out[#out + 1] = row.id .. "," .. row.shiny end
  local ok, err = love.filesystem.write(PATH, table.concat(out, "\n"))
  if not ok then error("Could not save Pokédex collection: " .. tostring(err)) end
  revision = revision + 1
end

function Collection.load()
  local entries = readAll()
  local ok, dex = pcall(function()
    local index = require("src.save_convert.ExternalDex").load(love.filesystem)
    return type(index) == "table" and require("src.save_convert.ExternalDex").pokedex(index) or {}
  end)
  if ok and type(dex) == "table" then
    for id, row in pairs(dex) do
      local entry = entries[id] or { caught = false, shiny = false }
      entry.caught = true
      entry.shiny = entry.shiny or row.shiny == true
      entry.locations = row.locations
      entries[id] = entry
    end
  end
  return entries
end

function Collection.revision()
  return revision
end

function Collection.lastInventoryPath()
  local path = love.filesystem.read("pokedex_inventory_path.txt")
  if type(path) ~= "string" then return "" end
  return path:gsub("[\r\n]", ""):gsub("^%s+", ""):gsub("%s+$", "")
end

function Collection.importInventory(inventory, inventoryPath)
  local ExternalDex = require("src.save_convert.ExternalDex")
  local state, why = ExternalDex.load(love.filesystem)
  if not state then return false, why end
  local nextState
  nextState, why = ExternalDex.syncInventory(state, inventory)
  if not nextState then return false, why end
  local body
  body, why = ExternalDex.save(love.filesystem, nextState)
  if not body then return false, why end
  revision = revision + 1
  local rememberedPath
  if type(inventoryPath) == "string" and inventoryPath ~= "" then
    local ok, whyPath = love.filesystem.write("pokedex_inventory_path.txt", inventoryPath)
    if not ok then rememberedPath = "The scan imported, but its path could not be remembered: " .. tostring(whyPath) end
  end
  return true, ExternalDex.count(nextState), rememberedPath
end

function Collection.homeCount()
  local Home = require("src.save_convert.ExternalHome")
  local state = Home.load(love.filesystem)
  return state and Home.count(state) or 0
end

function Collection.homeLocations(species)
  local Home = require("src.save_convert.ExternalHome")
  local state = Home.load(love.filesystem)
  local out = {}
  if not state then return out end
  for _, entry in ipairs(Home.list(state)) do
    if entry.record and entry.record.species == tonumber(species) then out[#out + 1] = entry end
  end
  return out
end

function Collection.copyExternalToHome(species)
  species = tonumber(species)
  if not species or species < 1 or species > 1025 then return false, "Choose a valid Pokédex entry." end
  local ExternalDex = require("src.save_convert.ExternalDex")
  local TransferRecord = require("src.save_convert.TransferRecord")
  local Home = require("src.save_convert.ExternalHome")
  local index, why = ExternalDex.load(love.filesystem)
  if not index then return false, why end
  local home
  home, why = Home.load(love.filesystem)
  if not home then return false, why end
  local locations = ExternalDex.locations(index, species)
  if #locations == 0 then return false, "No scanned save record is indexed for this Pokémon." end
  local copied, existing, skipped = 0, 0, 0
  for _, location in ipairs(locations) do
    local transfer, transferWhy = TransferRecord.fromIndexed(location)
    if transfer then
      local inserted
      for box = 1, Home.BOXES do
        if Home.free(home, box) then
          local nextHome
          nextHome, inserted = Home.deposit(home, transfer, box)
          if nextHome then
            home = nextHome
            if inserted and inserted.existing then existing = existing + 1 else copied = copied + 1 end
          end
          break
        end
      end
      if not inserted then skipped = skipped + 1 end
    else
      skipped = skipped + 1
      why = transferWhy
    end
  end
  if copied == 0 and existing == 0 then return false, why or "No complete Pokémon records were available to copy." end
  local saved
  saved, why = Home.save(love.filesystem, home)
  if not saved then return false, why end
  revision = revision + 1
  return true, copied, existing, skipped, Home.count(home)
end

function Collection.markCaught(id, shiny)
  id = tonumber(id)
  if not id or id < 1 or id > 1025 then return false end
  local entries = readAll()
  local entry = entries[id] or { caught = false, shiny = false }
  entry.caught = true
  if shiny then entry.shiny = true end
  entries[id] = entry
  writeAll(entries)
  return true
end

function Collection.unmarkCaught(id, shinyOnly)
  id = tonumber(id)
  if not id or id < 1 or id > 1025 then return false end
  local entries = readAll()
  local entry = entries[id]
  if not entry then return true end
  if shinyOnly then
    entry.shiny = false
    if not entry.caught then entries[id] = nil end
  else
    entries[id] = nil
  end
  writeAll(entries)
  return true
end

local function nationalNumber(payload)
  if type(payload) ~= "table" then return nil end
  local game = payload.game
  local data = game and game.data
  if payload.speciesId ~= nil then
    local ok, Pokemon = pcall(require, "src.core.game3.pokemon")
    if ok and Pokemon and Pokemon.national then
      local okN, number = pcall(Pokemon.national, payload.speciesId)
      if okN and tonumber(number) then return tonumber(number) end
    end
    local id = tonumber(payload.speciesId)
    if id and id >= 1 and id <= 251 then return id end
  end
  local species = payload.species
  if species == nil and payload.mon then species = payload.mon.species end
  if species == nil or type(data) ~= "table" then return nil end

  local gen1 = data.pokemon and data.pokemon[species]
  if type(gen1) == "table" and tonumber(gen1.dex) then return tonumber(gen1.dex) end

  local gen2Dex = data.gen2Pokedex
  local gen2Entry = gen2Dex and gen2Dex.entries and gen2Dex.entries[species]
  if type(gen2Entry) == "table" and tonumber(gen2Entry.dex) then
    return tonumber(gen2Entry.dex)
  end
  return nil
end

local function shinyCaught(payload)
  local mon = payload and payload.mon
  if type(mon) ~= "table" then return false end
  if mon.shiny == true or mon.isShiny == true then return true end
  if payload.speciesId ~= nil then
    local ok, Pokemon = pcall(require, "src.core.game3.pokemon")
    if ok and Pokemon and Pokemon.isShiny then
      local okS, result = pcall(Pokemon.isShiny, mon)
      if okS then return result == true end
    end
  elseif mon.dvs ~= nil then
    local ok, Mon = pcall(require, "src.battle.gen2.Mon")
    if ok and Mon and Mon.isShiny then
      local okS, result = pcall(Mon.isShiny, mon.dvs)
      if okS then return result == true end
    end
  end
  return false
end

function Collection.recordCaught(payload)
  local id = nationalNumber(payload)
  if not id or id < 1 or id > 1025 then return false end
  local entries = readAll()
  local entry = entries[id] or { caught = false, shiny = false }
  entry.caught = true
  if shinyCaught(payload) then entry.shiny = true end
  entries[id] = entry
  writeAll(entries)
  return true
end

return Collection
