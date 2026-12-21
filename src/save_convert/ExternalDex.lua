-- ExternalDex -- persistent read-only index of Pokémon found in external saves.
-- Records stay separate from the native Box until that game's conversion and
-- write rules are implemented. This preserves provenance without pretending a
-- scanned Pokémon can already be moved to every destination.
local Serializer = require("src.core.SaveSerializer")

local ExternalDex = { PATH = "box/external-dex.lua", FORMAT = 1 }

local function validText(value, max)
  return type(value) == "string" and #value > 0 and #value <= max and not value:find("%c")
end

local function locationKey(location)
  if type(location) ~= "table" then return nil end
  if location.kind == "party" and type(location.slot) == "number" then
    return "party:" .. tostring(location.slot)
  end
  if location.kind == "box" and type(location.box) == "number"
      and type(location.slot) == "number" then
    return "box:" .. tostring(location.box) .. ":" .. tostring(location.slot)
  end
end

function ExternalDex.new()
  return { format = ExternalDex.FORMAT, revision = 0, sources = {} }
end

function ExternalDex.validate(state)
  if type(state) ~= "table" or state.format ~= ExternalDex.FORMAT
      or type(state.revision) ~= "number" or state.revision < 0
      or state.revision ~= math.floor(state.revision) or type(state.sources) ~= "table" then
    return nil, "The external Pokédex index is invalid."
  end
  for id, source in pairs(state.sources) do
    if not validText(id, 512) or type(source) ~= "table" or source.id ~= id
        or not validText(source.title, 128) or type(source.generation) ~= "number"
        or source.generation < 1 or source.generation > 9
        or source.generation ~= math.floor(source.generation)
        or type(source.records) ~= "table" then
      return nil, "An external save source is invalid."
    end
    for recordId, record in pairs(source.records) do
      if not validText(recordId, 1024) or type(record) ~= "table"
          or record.id ~= recordId or type(record.mon) ~= "table"
          or type(record.mon.species) ~= "number" or record.mon.species < 1
          or record.mon.species ~= math.floor(record.mon.species)
          or type(record.mon.isShiny) ~= "boolean" or not locationKey(record.location) then
        return nil, "An external Pokémon record is invalid."
      end
      if record.mon.recordData ~= nil then
        local format = record.mon.recordFormat
        if type(format) ~= "string" or #format > 32
            or not format:match("^[a-z0-9_%-]+$")
            or type(record.mon.recordData) ~= "string"
            or #record.mon.recordData < 2 or #record.mon.recordData > 2048
            or #record.mon.recordData % 2 ~= 0
            or record.mon.recordData:find("[^0-9a-fA-F]") then
          return nil, "An external Pokémon's preserved record is invalid."
        end
      elseif record.mon.recordFormat ~= nil then
        return nil, "An external Pokémon record format has no saved record."
      end
    end
  end
  return state
end

function ExternalDex.sync(state, save)
  local valid, why = ExternalDex.validate(state)
  if not valid then return nil, why end
  if type(save) ~= "table" or type(save.source) ~= "table"
      or type(save.records) ~= "table" then
    return nil, "Read an external save before updating the Pokédex index."
  end
  local source = save.source
  local id = source.saveId or source.savePath
  if not validText(id, 512) or not validText(source.title, 128)
      or type(source.generation) ~= "number" then
    return nil, "The save needs a stable ID or path and detected game title."
  end
  local records = {}
  for _, record in ipairs(save.records) do
    local key = locationKey(record.location)
    if not key or type(record.species) ~= "number" or type(record.isShiny) ~= "boolean" then
      return nil, "A scanned Pokémon is missing its species, shiny state, or location."
    end
    local recordId = id .. "/" .. key
    records[recordId] = {
      id = recordId,
      mon = record.mon or record,
      location = record.location,
      origin = {
        adapter = source.adapter,
        title = source.title,
        generation = source.generation,
        saveId = source.saveId,
        savePath = source.savePath,
        location = record.location,
      },
    }
  end
  local nextState = {
    format = state.format,
    revision = state.revision + 1,
    sources = {},
  }
  for key, value in pairs(state.sources) do nextState.sources[key] = value end
  nextState.sources[id] = {
    id = id,
    title = source.title,
    generation = source.generation,
    path = source.savePath,
    adapter = source.adapter,
    records = records,
  }
  return nextState
end

function ExternalDex.syncInventory(state, inventory)
  if type(inventory) ~= "table" or type(inventory.saves) ~= "table" then
    return nil, "The scan inventory does not contain a saves list."
  end
  local nextState = state
  for _, scanned in ipairs(inventory.saves) do
    if type(scanned) ~= "table" or type(scanned.pokemon) ~= "table"
        or not validText(scanned.source_save, 512) or not validText(scanned.source_game, 128)
        or type(scanned.generation) ~= "number" then
      return nil, "A scanned save is missing its game, path, or Pokémon list."
    end
    local records = {}
    for _, pokemon in ipairs(scanned.pokemon) do
      if type(pokemon) ~= "table" or type(pokemon.species) ~= "number"
          or type(pokemon.is_shiny) ~= "boolean" or type(pokemon.location) ~= "string" then
        return nil, "A scanned Pokémon is missing species, shiny status, or location."
      end
      local box, boxSlot = pokemon.location:match("^Box (%d+), slot (%d+)$")
      local partySlot = pokemon.location:match("^Party slot (%d+)$")
      local location
      if box and boxSlot then
        location = { kind = "box", box = tonumber(box), slot = tonumber(boxSlot), label = pokemon.location }
      elseif partySlot then
        location = { kind = "party", slot = tonumber(partySlot), label = pokemon.location }
      else
        return nil, "A scanned Pokémon has an unknown box or party location."
      end
      local mon = {
        species = pokemon.species,
        isShiny = pokemon.is_shiny,
      }
      if type(pokemon.level) == "number" and pokemon.level >= 1 and pokemon.level <= 100 then
        mon.level = math.floor(pokemon.level)
      end
      if type(pokemon.nickname) == "string" and #pokemon.nickname <= 64 then
        mon.nickname = pokemon.nickname
      end
      if pokemon.record_data ~= nil or pokemon.record_format ~= nil then
        mon.recordData = pokemon.record_data
        mon.recordFormat = pokemon.record_format
      end
      records[#records + 1] = {
        species = pokemon.species,
        isShiny = pokemon.is_shiny,
        location = location,
        mon = mon,
      }
    end
    local updated, why = ExternalDex.sync(nextState, {
      source = {
        savePath = scanned.source_save,
        title = scanned.source_game,
        generation = scanned.generation,
        adapter = scanned.adapter or (scanned.generation == 8 and "switch_swsh" or "scan-json"),
      },
      records = records,
    })
    if not updated then return nil, why end
    nextState = updated
  end
  return nextState
end

function ExternalDex.removeSource(state, id)
  local valid, why = ExternalDex.validate(state)
  if not valid then return nil, why end
  if not state.sources[id] then return nil, "That save is not in the external Pokédex index." end
  local nextState = { format = state.format, revision = state.revision + 1, sources = {} }
  for key, value in pairs(state.sources) do
    if key ~= id then nextState.sources[key] = value end
  end
  return nextState
end

function ExternalDex.list(state)
  local out = {}
  for _, source in pairs(state.sources or {}) do
    for _, record in pairs(source.records or {}) do out[#out + 1] = record end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

function ExternalDex.count(state)
  local total = 0
  for _, source in pairs(state.sources or {}) do
    for _ in pairs(source.records or {}) do total = total + 1 end
  end
  return total
end

-- Aggregate source records into Pokédex rows while retaining every location.
function ExternalDex.pokedex(state)
  local rows = {}
  for _, record in ipairs(ExternalDex.list(state)) do
    local species = record.mon.species
    local row = rows[species]
    if not row then
      row = { species = species, caught = true, shiny = false, locations = {} }
      rows[species] = row
    end
    row.shiny = row.shiny or record.mon.isShiny
    row.locations[#row.locations + 1] = record
  end
  return rows
end

function ExternalDex.locations(state, species)
  local row = ExternalDex.pokedex(state)[species]
  return row and row.locations or {}
end

function ExternalDex.load(fs)
  local body = fs.read(ExternalDex.PATH)
  if not body then
    if fs.getInfo(ExternalDex.PATH) then return nil, "The external Pokédex index could not be read." end
    return ExternalDex.new()
  end
  local state, err = Serializer.decode(body)
  if not state then return nil, "The external Pokédex index could not be decoded: " .. tostring(err) end
  local valid, why = ExternalDex.validate(state)
  if not valid then return nil, why end
  return valid, nil, body
end

function ExternalDex.save(fs, state)
  local valid, why = ExternalDex.validate(state)
  if not valid then return nil, why end
  local body = Serializer.encode(valid)
  local ok = fs.write(ExternalDex.PATH, body)
  if not ok or fs.read(ExternalDex.PATH) ~= body then
    return nil, "The external Pokédex index could not be saved and verified."
  end
  return body
end

return ExternalDex
