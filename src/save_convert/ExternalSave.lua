-- ExternalSave -- registry for save adapters used by the standalone Pokédex.
--
-- Adapters handle title-specific save images. Identification and reads are
-- side-effect free. Read-only adapters can contribute to the Pokédex before
-- safe save writing and cross-generation conversion are implemented.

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
    and (adapter.write == nil or type(adapter.write) == "function")
    and (adapter.canTransfer == nil or type(adapter.canTransfer) == "function")
    and (adapter.convert == nil or type(adapter.convert) == "function")
end

function ExternalSave.register(adapter)
  if not validAdapter(adapter) then
    return nil, "A save adapter must provide id, title, identify and read."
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

function ExternalSave.identify(bytes)
  if type(bytes) ~= "string" or #bytes == 0 then
    return nil, "Choose a non-empty save file."
  end
  local best, bestScore, tied
  for _, id in ipairs(order) do
    local adapter = adapters[id]
    local ok, match = pcall(adapter.identify, bytes)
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

function ExternalSave.read(bytes, adapterId, source)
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
  local sourceId = type(source) == "table" and source.id or nil
  local sourcePath = type(source) == "table" and source.path or nil
  save.source = {
    adapter = found.id,
    title = save.title,
    generation = save.generation,
    saveId = sourceId,
    savePath = sourcePath,
  }
  for _, record in ipairs(save.records) do
    record.origin = {
      adapter = found.id,
      title = save.title,
      generation = record.generation or save.generation,
      saveId = sourceId,
      savePath = sourcePath,
      location = record.location,
    }
  end
  return save
end

function ExternalSave.write(adapterId, bytes, changes)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The selected save adapter is unavailable." end
  if type(adapter.write) ~= "function" then return nil, "This save format is read-only for now." end
  if type(bytes) ~= "string" or type(changes) ~= "table" then
    return nil, "A save image and change list are required."
  end
  local ok, output, message = pcall(adapter.write, bytes, changes)
  if not ok then return nil, "The save writer failed safely: " .. tostring(output) end
  if type(output) ~= "string" then return nil, message or "The save writer did not return a save image." end
  return output
end

function ExternalSave.writeFile(adapterId, path, changes)
  require("src.save_convert.ExternalAdapters").install(ExternalSave)
  local SaveData = require("src.core.SaveData")
  local function readFile(name)
    local file, why = SaveData.openNative(name, "rb")
    if not file then return nil, why end
    local bytes = file:read("*a")
    file:close()
    return bytes
  end
  local function writeFile(name, bytes)
    local file, why = SaveData.openNative(name, "wb")
    if not file then return nil, why end
    local ok, err = file:write(bytes)
    if file.flush then file:flush() end
    file:close()
    if ok == nil then return nil, err end
    return true
  end
  local original, why = readFile(path)
  if not original then return nil, "Could not read external save: " .. tostring(why) end
  local output
  output, why = ExternalSave.write(adapterId, original, changes)
  if not output then return nil, why end
  local checked
  checked, why = ExternalSave.read(output, adapterId)
  if not checked then return nil, "The staged save failed format verification: " .. tostring(why) end
  local backup, temp = path .. ".g1r.bak", path .. ".g1r.tmp"
  local ok
  ok, why = writeFile(backup, original)
  if not ok then return nil, "Could not back up the external save: " .. tostring(why) end
  ok, why = writeFile(temp, output)
  if not ok then return nil, "Could not stage the external save: " .. tostring(why) end
  local staged
  staged, why = readFile(temp)
  if staged ~= output then return nil, "The staged save did not verify; original is untouched." end
  ok, why = writeFile(path, output)
  local applied = ok and readFile(path)
  if not applied or applied ~= output or not ExternalSave.read(applied, adapterId) then
    writeFile(path, original)
    return nil, "Could not verify the changed save; the original was restored."
  end
  pcall(SaveData.removeNative, temp)
  return true, checked, backup
end

function ExternalSave.canTransfer(adapterId, record, destination)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The source save adapter is unavailable." end
  if type(adapter.canTransfer) ~= "function" then return nil, "Transfer rules for this format are not implemented yet." end
  local ok, allowed, message, details = pcall(adapter.canTransfer, record, destination)
  if not ok then return nil, "Transfer compatibility check failed safely: " .. tostring(allowed) end
  if allowed ~= true then return nil, message or "This Pokémon cannot move to that save.", details end
  return true, details
end

function ExternalSave.convert(adapterId, record, destination)
  local adapter = adapters[adapterId]
  if not adapter then return nil, "The source save adapter is unavailable." end
  if type(adapter.convert) ~= "function" then return nil, "Conversion for this format is not implemented yet." end
  local ok, converted, message = pcall(adapter.convert, record, destination)
  if not ok then return nil, "Pokémon conversion failed safely: " .. tostring(converted) end
  if type(converted) ~= "table" then return nil, message or "The adapter could not convert this Pokémon." end
  return converted
end

function ExternalSave.list()
  local out = {}
  for _, id in ipairs(order) do
    local adapter = adapters[id]
    out[#out + 1] = { id = id, title = adapter.title, readOnly = adapter.write == nil }
  end
  return out
end

return ExternalSave
