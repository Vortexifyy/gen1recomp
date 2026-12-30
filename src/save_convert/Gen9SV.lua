-- PLA save reader and backed-up writer for decrypted SwishCrypto block saves.
local Gen8Save = require("src.save_convert.Gen8Save")
local Gen9SV = {}

local BOX_KEY, PARTY_KEY = 0x0D66012C, 0x3AA1A9AD
local BOX_COUNT, BOX_SLOTS = 32, 30
local STORED_SIZE, PARTY_SIZE = 0x158, 0x158
local BOX_BYTES = BOX_COUNT * BOX_SLOTS * STORED_SIZE
local PARTY_BYTES = 6 * PARTY_SIZE + 1

local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  if not d then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end
local function toHex(s)
  return (s:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end
local function fromHex(s, size)
  if type(s) ~= "string" or #s ~= size * 2 or s:find("[^0-9a-fA-F]") then return nil end
  return (s:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end
local function replace(s, offset, value)
  return s:sub(1, offset) .. value .. s:sub(offset + #value + 1)
end
local function decode(raw, stored)
  if stored then raw = raw .. string.rep(string.char(0), PARTY_SIZE - STORED_SIZE) end
  local mon = Gen8Save.decodeRecord(raw)
  if mon then mon.isShiny = mon.shiny end
  return mon
end
local function loadBlocks(bytes)
  local blocks, why = Gen8Save.decodeContainer(bytes)
  if not blocks then return nil, why end
  local box, party = blocks[BOX_KEY], blocks[PARTY_KEY]
  if not box or #box.data < BOX_BYTES then return nil, "Scarlet / Violet box storage block is missing or unsupported." end
  if not party or #party.data < PARTY_BYTES then return nil, "Scarlet / Violet party block is missing or unsupported." end
  return blocks, box, party
end

function Gen9SV.read(bytes)
  local blocks, box, party = loadBlocks(bytes)
  if not blocks then return nil, box end
  local records = {}
  for index = 0, BOX_COUNT * BOX_SLOTS - 1 do
    local raw = box.data:sub(index * STORED_SIZE + 1, (index + 1) * STORED_SIZE)
    local mon = decode(raw, true)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pk9"
      mon.location = { kind = "box", box = math.floor(index / BOX_SLOTS) + 1,
        slot = index % BOX_SLOTS + 1,
        label = ("Box %d, slot %d"):format(math.floor(index / BOX_SLOTS) + 1, index % BOX_SLOTS + 1) }
      records[#records + 1] = mon
    end
  end
  local count = math.min(party.data:byte(6 * PARTY_SIZE + 1) or 0, 6)
  for slot = 0, count - 1 do
    local raw = party.data:sub(slot * PARTY_SIZE + 1, (slot + 1) * PARTY_SIZE)
    local mon = decode(raw, false)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pk9"
      mon.location = { kind = "party", slot = slot + 1, label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return { generation = 8, title = "Scarlet / Violet", records = records, warnings = {} }
end

function Gen9SV.write(bytes, changes)
  local blocks, box, party = loadBlocks(bytes)
  if not blocks then return nil, box end
  if type(changes) ~= "table" then return nil, "Scarlet / Violet save changes are missing." end
  local boxData, partyData = box.data, party.data
  local partyCount = math.min(partyData:byte(6 * PARTY_SIZE + 1) or 0, 6)
  local removals = {}
  for _, item in ipairs(changes.remove or {}) do removals[#removals + 1] = item end
  table.sort(removals, function(a, b)
    local la, lb = a.location or a, b.location or b
    if la.kind == "party" and lb.kind == "party" then return (la.slot or 0) > (lb.slot or 0) end
    return la.kind == "party" and lb.kind ~= "party"
  end)
  for _, item in ipairs(removals) do
    local loc = item.location or item
    local boxRaw = fromHex(item.recordData or item.record_data or "", STORED_SIZE)
    local partyRaw = fromHex(item.recordData or item.record_data or "", PARTY_SIZE)
    if loc.kind == "box" and boxRaw and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * STORED_SIZE
      if boxData:sub(offset + 1, offset + STORED_SIZE) ~= boxRaw then
        return nil, "That Pokémon changed in the Scarlet / Violet save. Reload before moving it."
      end
      boxData = replace(boxData, offset, string.rep(string.char(0), STORED_SIZE))
    elseif loc.kind == "party" and partyRaw and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = (loc.slot - 1) * PARTY_SIZE
      if partyData:sub(offset + 1, offset + PARTY_SIZE) ~= partyRaw then
        return nil, "That party Pokémon changed in the Scarlet / Violet save. Reload before moving it."
      end
      local chunks = {}
      for slot = 0, partyCount - 1 do
        if slot ~= loc.slot - 1 then chunks[#chunks + 1] = partyData:sub(slot * PARTY_SIZE + 1, (slot + 1) * PARTY_SIZE) end
      end
      chunks[#chunks + 1] = string.rep(string.char(0), PARTY_SIZE)
      partyData = table.concat(chunks) .. string.char(partyCount - 1) .. partyData:sub(6 * PARTY_SIZE + 2)
      partyCount = partyCount - 1
    else
      return nil, "Choose a valid Scarlet / Violet PC or party location."
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "", PARTY_SIZE)
    if not raw or not decode(raw, false) then
      return nil, "Only valid Gen 9 Pokémon records can be moved into Scarlet / Violet."
    end
    local loc = item.location or {}
    if loc.kind == "party" then
      if partyCount >= 6 then return nil, "The Scarlet / Violet party is full." end
      partyData = replace(partyData, partyCount * PARTY_SIZE, raw)
      partyCount = partyCount + 1
      partyData = replace(partyData, 6 * PARTY_SIZE, string.char(partyCount))
    else
      local target = type(loc.box) == "number" and loc.box or nil
      if target and (target < 1 or target > BOX_COUNT) then return nil, "Choose a valid Scarlet / Violet box." end
      local first = target and (target - 1) * BOX_SLOTS or 0
      local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
      local free
      for index = first, last do
        local offset = index * STORED_SIZE
        if not decode(boxData:sub(offset + 1, offset + STORED_SIZE), true) then free = offset; break end
      end
      if not free then return nil, target and "The selected Scarlet / Violet box is full." or "Scarlet / Violet storage is full." end
      boxData = replace(boxData, free, raw:sub(1, STORED_SIZE))
    end
  end
  box.data, party.data = boxData, partyData
  local output, why = Gen8Save.encodeContainer(blocks)
  if not output then return nil, why end
  local checked, checkWhy = Gen9SV.read(output)
  if not checked then return nil, "The staged Scarlet / Violet save failed verification: " .. tostring(checkWhy) end
  return output
end

function Gen9SV.adapter(id, title)
  return {
    id = id, title = title,
    identify = function(bytes) return Gen9SV.read(bytes) and 1 or false end,
    read = Gen9SV.read,
    write = Gen9SV.write,
  }
end

return Gen9SV
