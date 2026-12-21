-- ExternalSave -- registry for save adapters used by the standalone Pokédex.
--
-- Adapters handle decrypted, title-specific save images. Detection and reads
-- are side-effect free; writes return a new byte string and never edit input.
-- Existing cartridge codecs remain in SaveConvert. New console save families
-- register here without coupling their layouts to the Gen 1-3 cart codecs.

local ExternalSave = {}
local adapters = {}
local order = {}

local function validId(id)
  return type(id) == "string" and id:match("^[a-z0-9][a-z0-9_%-]*$") ~= nil
end

local function validAdapter(adapter)
  return type(adapter) == "table"
    and validId(adapter.id)
    and type(adapter.title) == "string" and adapter.title ~= ""
    and type(adapter.identify) == "function"
    and type(adapter.read) == "function"
    and type(adapter.write) == "function"
    and type(adapter.canTransfer) == "function"
    and type(adapter.convert) == "function"
end

function ExternalSave.register(adapter)
  if not validAdapter(adapter) then
    return nil, "A save adapter must provide id, title, identify, read, write, canTransfer and convert."
  end
  if adapters[adapter.id] then
    return nil, "A save adapter is already registered as " .. adapter.id .. "."
  end
  adapters[adapter.id] = adapter
  order[#order + 1] = adapter.id
  return true
end

function ExternalSave.get(id)
  return adapters[id]
end

-- Returns { adapter, title, confidence, details } or nil, message.
-- A tie at the best confidence is rejected so the caller never guesses which
-- save layout should be used.
function ExternalSave.identify(bytes)
  if type(bytes) ~= "string" or #bytes == 0 then
    return nil, "Choose a non-empty save file."
  end
  local best, bestScore, tied
  for _, id in ipairs(order) do
    local adapter = adapters[id]
    local ok, match, details = pcall(adapter.identify, bytes)
    if ok and match then
      local score = type(match) == "number" and match or 1
      if score > 0 then
        if bestScore == nil or score > bestScore then
          best, bestScore, tied = adapter, score, false
        elseif score == bestScore then
          tied = true
        end
      end
    end
  end
  if tied then return nil, "More than one save format matched; choose the game format manually." end
  if not best then return nil, "No installed save adapter recognizes this file." end
  return { adapter = best.id, title = best.title, confidence = bestScore }
end

function ExternalSave.read(bytes, adapterId)
  local found, why
  if adapterId then
    found = adapters[adapterId]
    if not found then return nil, "The selected save adapter is unavailable." end
  else
    local result
    result, why = ExternalSave.identify(bytes)
    if not result then return nil, why end
    found = adapters[result.adapter]
  end
  local ok, save, message = pcall(found.read, bytes)
  if not ok then return nil, "The save reader failed safely: " .. tostring(save) end
  if type(save) ~= "table" or type(save.records) ~= "table" then
    return nil, message or "The save reader returned an invalid record list."
  end
  save.adapter = found.id
  save.title = save.title or found.title
  return save
end

function ExternalSave.write(adapterId, bytes, changes)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The selected save adapter is unavailable." end
  if type(bytes) ~= "string" or type(changes) ~= "table" then
    return nil, "A save image and change list are required."
  end
  local ok, output, message = pcall(adapter.write, bytes, changes)
  if not ok then return nil, "The save writer failed safely: " .. tostring(output) end
  if type(output) ~= "string" then return nil, message or "The save writer did not return a save image." end
  return output
end

function ExternalSave.canTransfer(adapterId, record, destination)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The source save adapter is unavailable." end
  local ok, allowed, message, details = pcall(adapter.canTransfer, record, destination)
  if not ok then return nil, "Transfer compatibility check failed safely: " .. tostring(allowed) end
  if allowed ~= true then return nil, message or "This Pokémon cannot move to that save.", details end
  return true, details
end

function ExternalSave.convert(adapterId, record, destination)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The source save adapter is unavailable." end
  local ok, converted, message = pcall(adapter.convert, record, destination)
  if not ok then return nil, "Pokémon conversion failed safely: " .. tostring(converted) end
  if type(converted) ~= "table" then return nil, message or "The adapter could not convert this Pokémon." end
  return converted
end

function ExternalSave.list()
  local out = {}
  for _, id in ipairs(order) do
    local adapter = adapters[id]
    out[#out + 1] = { id = id, title = adapter.title }
  end
  return out
end

return ExternalSave
