-- TransferRecord -- lossless, generation-neutral envelope for external Pokémon.
-- Source records are retained verbatim until a destination adapter explicitly
-- converts them. This keeps ORAS PK6 and future Switch formats extensible.
local TransferRecord = { FORMAT = 1 }

local function validHex(value)
  return type(value) == "string" and #value >= 2 and #value <= 2048
    and #value % 2 == 0 and value:find("[^0-9a-fA-F]") == nil
end

function TransferRecord.fromIndexed(record)
  if type(record) ~= "table" or type(record.mon) ~= "table"
      or type(record.origin) ~= "table" then
    return nil, "Choose a complete external Pokémon record."
  end
  local mon, origin = record.mon, record.origin
  local validFormat = type(mon.recordFormat) == "string"
    and #mon.recordFormat <= 32 and mon.recordFormat:match("^[a-z0-9_%-]+$") ~= nil
  if not validFormat or not validHex(mon.recordData) then
    return nil, "This inventory entry has no complete serialized Pokémon record. Rescan its save with the current scanner."
  end
  if type(mon.species) ~= "number" or mon.species < 1
      or type(mon.isShiny) ~= "boolean" or type(origin.title) ~= "string"
      or type(origin.savePath) ~= "string" or type(origin.location) ~= "table" then
    return nil, "The Pokémon's source details are incomplete."
  end
  if mon.level ~= nil and (type(mon.level) ~= "number" or mon.level < 1
      or mon.level > 100 or mon.level ~= math.floor(mon.level)) then
    return nil, "The Pokémon level is invalid."
  end
  if mon.nickname ~= nil and (type(mon.nickname) ~= "string" or #mon.nickname > 64
      or mon.nickname:find("%c")) then
    return nil, "The Pokémon nickname is invalid."
  end
  return {
    format = TransferRecord.FORMAT,
    species = mon.species,
    isShiny = mon.isShiny,
    level = mon.level,
    nickname = mon.nickname,
    recordFormat = mon.recordFormat,
    recordData = mon.recordData:lower(),
    origin = {
      adapter = origin.adapter,
      title = origin.title,
      generation = origin.generation,
      saveId = origin.saveId,
      savePath = origin.savePath,
      location = {
        kind = origin.location.kind,
        box = origin.location.box,
        slot = origin.location.slot,
        label = origin.location.label,
      },
    },
  }
end

function TransferRecord.validate(record)
  if type(record) ~= "table" or record.format ~= TransferRecord.FORMAT then
    return nil, "The transfer record format is invalid."
  end
  local copy, why = TransferRecord.fromIndexed({
    mon = {
      species = record.species, isShiny = record.isShiny,
      level = record.level, nickname = record.nickname,
      recordFormat = record.recordFormat, recordData = record.recordData,
    },
    origin = record.origin,
  })
  if not copy then return nil, why end
  return copy
end

-- Destination adapters can expose canTransfer(envelope) and convert(envelope).
-- No adapter mutates the source envelope; save writers must return a new image.
function TransferRecord.prepare(record, destination)
  local valid, why = TransferRecord.validate(record)
  if not valid then return nil, why end
  if type(destination) ~= "table" then return nil, "Choose a destination save adapter." end
  if type(destination.canTransfer) ~= "function" or type(destination.convert) ~= "function" then
    return nil, "The destination adapter does not support Pokémon transfers yet."
  end
  local ok, allowed, reason = pcall(destination.canTransfer, valid)
  if not ok then return nil, "Destination compatibility check failed safely: " .. tostring(allowed) end
  if allowed ~= true then return nil, reason or "This Pokémon cannot move to that destination." end
  local convertedOk, converted, convertWhy = pcall(destination.convert, valid)
  if not convertedOk then return nil, "Pokémon conversion failed safely: " .. tostring(converted) end
  if type(converted) ~= "table" then return nil, convertWhy or "The destination could not convert this Pokémon." end
  return converted
end

return TransferRecord
