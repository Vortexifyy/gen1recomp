-- Legends: Z-A reader and backed-up writer for SwishCrypto block saves.
local Gen8Save = require("src.save_convert.Gen8Save")
local Gen9ZA = {}

local BOX_KEY, PARTY_KEY, REVISION_KEY = 0x0D66012C, 0x3AA1A9AD, 0x0926555A
local BOX_COUNT, BOX_SLOTS = 32, 30
local PARTY_SIZE, BOX_SLOT, PARTY_SLOT = 0x158, 0x198, 0x1E0
local BOX_BYTES = BOX_COUNT * BOX_SLOTS * BOX_SLOT
local PARTY_BYTES = 6 * PARTY_SLOT
local ZERO_PARTY_SLOT = string.rep(string.char(0), PARTY_SLOT)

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
local function decode(raw)
  if #raw ~= PARTY_SIZE then return nil end
  local mon = Gen8Save.decodeRecord(raw)
  if mon then mon.isShiny = mon.shiny end
  return mon
end
local function partyCount(data)
  local count = 0
  for slot = 0, 5 do
    if not decode(data:sub(slot * PARTY_SLOT + 1, slot * PARTY_SLOT + PARTY_SIZE), false) then break end
    count = count + 1
  end
  return count
end
local function loadBlocks(bytes)
  local blocks, why = Gen8Save.decodeContainer(bytes)
  if not blocks then return nil, why end
  local box, party = blocks[BOX_KEY], blocks[PARTY_KEY]
  if not box or #box.data < BOX_BYTES then return nil, "Legends: Z-A box storage block is missing or unsupported." end
  if not party or #party.data < PARTY_BYTES then return nil, "Legends: Z-A party block is missing or unsupported." end
  return blocks, box, party
end

function Gen9ZA.read(bytes)
  local blocks, box, party = loadBlocks(bytes)
  if not blocks then return nil, box end
  local records = {}
  for index = 0, BOX_COUNT * BOX_SLOTS - 1 do
    local offset = index * BOX_SLOT
    local raw = box.data:sub(offset + 1, offset + PARTY_SIZE)
    local mon = decode(raw)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pa9"
      mon.location = { kind = "box", box = math.floor(index / BOX_SLOTS) + 1,
        slot = index % BOX_SLOTS + 1,
        label = ("Box %d, slot %d"):format(math.floor(index / BOX_SLOTS) + 1, index % BOX_SLOTS + 1) }
      records[#records + 1] = mon
    end
  end
  local count = partyCount(party.data)
  for slot = 0, count - 1 do
    local offset = slot * PARTY_SLOT
    local raw = party.data:sub(offset + 1, offset + PARTY_SIZE)
    local mon = decode(raw)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pa9"
      mon.location = { kind = "party", slot = slot + 1, label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return { generation = 8, title = "Legends: Z-A", records = records, warnings = {} }
end

function Gen9ZA.write(bytes, changes)
  local blocks, box, party = loadBlocks(bytes)
  if not blocks then return nil, box end
  if type(changes) ~= "table" then return nil, "Legends: Z-A save changes are missing." end
  local boxData, partyData = box.data, party.data
  local partyCount = partyCount(partyData)
  local removals = {}
  for _, item in ipairs(changes.remove or {}) do removals[#removals + 1] = item end
  table.sort(removals, function(a, b)
    local la, lb = a.location or a, b.location or b
    if la.kind == "party" and lb.kind == "party" then return (la.slot or 0) > (lb.slot or 0) end
    return la.kind == "party" and lb.kind ~= "party"
  end)
  for _, item in ipairs(removals) do
    local loc = item.location or item
    local boxRaw = fromHex(item.recordData or item.record_data or "", PARTY_SIZE)
    local partyRaw = fromHex(item.recordData or item.record_data or "", PARTY_SIZE)
    if loc.kind == "box" and boxRaw and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * BOX_SLOT
      if boxData:sub(offset + 1, offset + PARTY_SIZE) ~= boxRaw then
        return nil, "That Pokémon changed in the Legends: Z-A save. Reload before moving it."
      end
      boxData = replace(boxData, offset, string.rep(string.char(0), BOX_SLOT))
    elseif loc.kind == "party" and partyRaw and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = (loc.slot - 1) * PARTY_SLOT
      if partyData:sub(offset + 1, offset + PARTY_SIZE) ~= partyRaw then
        return nil, "That party Pokémon changed in the Legends: Z-A save. Reload before moving it."
      end
      local chunks = {}
      for slot = 0, partyCount - 1 do
        if slot ~= loc.slot - 1 then chunks[#chunks + 1] = partyData:sub(slot * PARTY_SLOT + 1, (slot + 1) * PARTY_SLOT) end
      end
      chunks[#chunks + 1] = ZERO_PARTY_SLOT
      partyData = table.concat(chunks) .. partyData:sub(6 * PARTY_SLOT + 1)
      partyCount = partyCount - 1
    else
      return nil, "Choose a valid Legends: Z-A PC or party location."
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "", PARTY_SIZE)
    if not raw or not decode(raw) then
      return nil, "Only valid Gen 9 Pokémon records can be moved into Legends: Z-A."
    end
    local loc = item.location or {}
    if loc.kind == "party" then
      if partyCount >= 6 then return nil, "The Legends: Z-A party is full." end
      local offset = partyCount * PARTY_SLOT
      partyData = replace(partyData, offset, raw)
      if blocks[REVISION_KEY] and u32(blocks[REVISION_KEY].data, 0) ~= 0 then
        partyData = replace(partyData, offset + PARTY_SIZE, string.char(1))
      end
      partyData = replace(partyData, offset + 0x1A0, string.char(1))
      partyCount = partyCount + 1
    else
      local target = type(loc.box) == "number" and loc.box or nil
      if target and (target < 1 or target > BOX_COUNT) then return nil, "Choose a valid Legends: Z-A box." end
      local first = target and (target - 1) * BOX_SLOTS or 0
      local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
      local free
      for index = first, last do
        local offset = index * BOX_SLOT
        if not decode(boxData:sub(offset + 1, offset + PARTY_SIZE)) then free = offset; break end
      end
      if not free then return nil, target and "The selected Legends: Z-A box is full." or "Legends: Z-A storage is full." end
      boxData = replace(boxData, free, raw)
      if blocks[REVISION_KEY] and u32(blocks[REVISION_KEY].data, 0) ~= 0 then
        boxData = replace(boxData, free + PARTY_SIZE, string.char(1))
      end
    end
  end
  box.data, party.data = boxData, partyData
  local output, why = Gen8Save.encodeContainer(blocks)
  if not output then return nil, why end
  local checked, checkWhy = Gen9ZA.read(output)
  if not checked then return nil, "The staged Legends: Z-A save failed verification: " .. tostring(checkWhy) end
  return output
end

function Gen9ZA.adapter(id, title)
  return {
    id = id, title = title,
    identify = function(bytes) return Gen9ZA.read(bytes) and 1 or false end,
    read = Gen9ZA.read,
    write = Gen9ZA.write,
  }
end

return Gen9ZA
