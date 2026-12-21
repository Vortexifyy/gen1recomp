-- Gen4Save -- read-only scanner for raw Nintendo DS Gen 4 save images.
-- Reads the latest valid general and storage blocks from Diamond/Pearl,
-- Platinum, or HeartGold/SoulSilver. Input is the 0x80000 raw save image.

local bit = require("bit")
local Pokemon = require("src.save_convert.Gen45Pokemon")
local Gen4Save = {}

local PARTITION = 0x40000
local SAVE_SIZE = 0x80000
local BOX_COUNT, BOX_SLOTS = 18, 30
local PARTY_SLOTS, PARTY_STRIDE = 6, 236

local LAYOUTS = {
  { id = "dp", name = "Diamond / Pearl", general = 0xC100,
    storage = 0x121E0, storageStart = 0xC100, footer = 0x14,
    party = 0x98, boxBase = 4, boxStride = 0xFF0 },
  { id = "pt", name = "Platinum", general = 0xCF2C,
    storage = 0x121E4, storageStart = 0xCF2C, footer = 0x14,
    party = 0xA0, boxBase = 4, boxStride = 0xFF0 },
  { id = "hgss", name = "HeartGold / SoulSilver", general = 0xF628,
    storage = 0x12310, storageStart = 0xF700, footer = 0x10,
    party = 0x98, boxBase = 0, boxStride = 0x1000 },
}

local function u16(bytes, offset)
  local a, b = bytes:byte(offset + 1, offset + 2)
  return a + b * 256
end

local function u32(bytes, offset)
  local a, b, c, d = bytes:byte(offset + 1, offset + 4)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function crc16(bytes, offset, length)
  local top, bot = 0xFF, 0xFF
  for i = offset + 1, offset + length do
    local x = bit.bxor(bytes:byte(i), top)
    x = bit.bxor(x, bit.rshift(x, 4))
    top = bit.band(bit.bxor(bot, bit.rshift(x, 3), bit.lshift(x, 4)), 0xFF)
    bot = bit.band(bit.bxor(x, bit.lshift(x, 5)), 0xFF)
  end
  return top * 256 + bot
end

local function byteTable(value)
  local out = {}
  for i = 1, #value do out[i] = value:byte(i) end
  return out
end

local function p16(bytes, offset, value)
  bytes[offset + 1] = value % 256
  bytes[offset + 2] = math.floor(value / 256) % 256
end

local function replace(bytes, offset, value)
  for i = 1, #value do bytes[offset + i] = value:byte(i) end
end

local function tableSlice(bytes, offset, length)
  local out = {}
  for i = 1, length do out[i] = string.char(bytes[offset + i]) end
  return table.concat(out)
end

local function toHex(value)
  return (value:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

local function fromHex(value)
  if type(value) ~= "string" or #value ~= Pokemon.SIZE * 2 or value:find("[^0-9a-fA-F]") then return nil end
  return (value:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function validBlock(bytes, base, offset, size, footerSize)
  if base + offset + size > #bytes then return false end
  local expected = u16(bytes, base + offset + size - 2)
  return crc16(bytes, base + offset, size - footerSize) == expected
end

local function newer(bytes, left, right, offset, size)
  local a = u32(bytes, left + offset + size - 0x14)
  local b = u32(bytes, right + offset + size - 0x14)
  if a == 0xFFFFFFFF and b ~= 0xFFFFFFFE then return right end
  if b == 0xFFFFFFFF and a ~= 0xFFFFFFFE then return left end
  if a > b then return left end
  if b > a then return right end
  local minorA = u32(bytes, left + offset + size - 0x10)
  local minorB = u32(bytes, right + offset + size - 0x10)
  return minorB > minorA and right or left
end

local function latestBlock(bytes, offset, size, footerSize)
  local validA = validBlock(bytes, 0, offset, size, footerSize)
  local validB = validBlock(bytes, PARTITION, offset, size, footerSize)
  if validA and validB then return newer(bytes, 0, PARTITION, offset, size) end
  if validA then return 0 end
  if validB then return PARTITION end
  return nil
end

local function detect(bytes, expected)
  if type(bytes) ~= "string" or #bytes ~= SAVE_SIZE then
    return nil, "Gen 4 support currently expects a 512 KB raw .sav image."
  end
  local found
  for _, layout in ipairs(LAYOUTS) do
    if not expected or layout.id == expected then
      local generalBase = latestBlock(bytes, 0, layout.general, layout.footer)
      local storageBase = latestBlock(bytes, layout.storageStart, layout.storage, layout.footer)
      if generalBase ~= nil and storageBase ~= nil then
        if found then return nil, "More than one Gen 4 save layout matched; refusing to guess." end
        found = { layout = layout, generalBase = generalBase, storageBase = storageBase }
      end
    end
  end
  if not found then return nil, "No valid Diamond/Pearl, Platinum, or HeartGold/SoulSilver save blocks were found." end
  return found
end

local function decodeSlot(bytes, offset, location, records, warnings)
  local packed = bytes:sub(offset + 1, offset + Pokemon.SIZE)
  if #packed ~= Pokemon.SIZE or packed:find("[^%z]") == nil then return end
  local mon, why = Pokemon.decode(packed)
  if not mon then
    if why ~= "This storage slot is empty." then
      warnings[#warnings + 1] = ("Unreadable Pokémon at %s: %s"):format(location.label, tostring(why))
    end
    return
  end
  mon.generation = 4
  mon.recordData, mon.recordFormat = toHex(packed), "pk136"
  mon.location = location
  records[#records + 1] = mon
end

function Gen4Save.read(bytes, expected)
  local selected, why = detect(bytes, expected)
  if not selected then return nil, why end
  local layout, records, warnings = selected.layout, {}, {}
  for box = 0, BOX_COUNT - 1 do
    local start = selected.storageBase + layout.storageStart + layout.boxBase + box * layout.boxStride
    for slot = 0, BOX_SLOTS - 1 do
      decodeSlot(bytes, start + slot * Pokemon.SIZE,
        { kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1) }, records, warnings)
    end
  end
  local partyOffset = selected.generalBase + layout.party
  local count = math.min(bytes:byte(partyOffset - 3) or 0, PARTY_SLOTS)
  for slot = 0, count - 1 do
    decodeSlot(bytes, partyOffset + slot * PARTY_STRIDE,
      { kind = "party", slot = slot + 1, label = ("Party slot %d"):format(slot + 1) },
      records, warnings)
  end
  return {
    generation = 4, title = layout.name, records = records, warnings = warnings,
    saveOffset = selected.generalBase, storageOffset = selected.storageBase, readOnly = true,
  }
end

function Gen4Save.write(bytes, changes, expected)
  local selected, why = detect(bytes, expected)
  if not selected then return nil, why end
  if type(changes) ~= "table" then return nil, "Gen 4 save changes are missing." end
  local output = byteTable(bytes)
  local layout = selected.layout
  local partyOffset = selected.generalBase + layout.party
  local partyCount = math.min(bytes:byte(partyOffset - 3) or 0, PARTY_SLOTS)
  local removals = {}
  for _, item in ipairs(changes.remove or {}) do removals[#removals + 1] = item end
  table.sort(removals, function(a, b)
    local la, lb = a.location or a, b.location or b
    if la.kind == "party" and lb.kind == "party" then return (la.slot or 0) > (lb.slot or 0) end
    return la.kind == "party" and lb.kind ~= "party"
  end)
  local partyChanged, storageChanged = false, false
  for _, item in ipairs(removals) do
    local loc = item.location or item
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not Pokemon.decode(raw) then return nil, "A selected Gen 4 Pokémon has invalid record data." end
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = selected.storageBase + layout.storageStart + layout.boxBase
        + ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * Pokemon.SIZE
      if bytes:sub(offset + 1, offset + Pokemon.SIZE) ~= raw then
        return nil, "That Pokémon changed in the Gen 4 save. Reload before moving it."
      end
      replace(output, offset, string.rep("\\0", Pokemon.SIZE))
      storageChanged = true
    elseif loc.kind == "party" and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = partyOffset + (loc.slot - 1) * PARTY_STRIDE
      if bytes:sub(offset + 1, offset + Pokemon.SIZE) ~= raw then
        return nil, "That party Pokémon changed in the Gen 4 save. Reload before moving it."
      end
      for slot = loc.slot - 1, partyCount - 2 do
        local sourceOffset = partyOffset + (slot + 1) * PARTY_STRIDE
        local targetOffset = partyOffset + slot * PARTY_STRIDE
        replace(output, targetOffset, tableSlice(output, sourceOffset, PARTY_STRIDE))
      end
      replace(output, partyOffset + (partyCount - 1) * PARTY_STRIDE, string.rep("\\0", PARTY_STRIDE))
      partyCount = partyCount - 1
      output[partyOffset - 3] = partyCount
      partyChanged = true
    else
      return nil, "Choose a valid Gen 4 PC or party location."
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not Pokemon.decode(raw) then
      return nil, "Only valid Gen 4/5 Pokémon records can be moved into this save."
    end
    local loc = item.location or {}
    if loc.kind == "party" then return nil, "Move Pokémon into a PC box; party placement is not supported yet." end
    local target = type(loc.box) == "number" and loc.box or nil
    if target and (target < 1 or target > BOX_COUNT) then return nil, "Choose a valid Gen 4 box." end
    local first = target and (target - 1) * BOX_SLOTS or 0
    local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
    local free
    for slot = first, last do
      local offset = selected.storageBase + layout.storageStart + layout.boxBase + slot * Pokemon.SIZE
      if not Pokemon.decode(tableSlice(output, offset, Pokemon.SIZE)) then free = offset; break end
    end
    if not free then return nil, target and "The selected Gen 4 box is full." or "Gen 4 storage is full." end
    replace(output, free, raw)
    storageChanged = true
  end
  if partyChanged then
    local blockOffset = selected.generalBase
    local bodyLength = layout.general - layout.footer
    local chunks = {}
    for i = 1, #output, 4096 do chunks[#chunks + 1] = string.char(unpack(output, i, math.min(i + 4095, #output))) end
    local out = table.concat(chunks)
    p16(output, blockOffset + layout.general - 2, crc16(out, blockOffset, bodyLength))
  end
  if storageChanged then
    local blockOffset = selected.storageBase + layout.storageStart
    local bodyLength = layout.storage - layout.footer
    local chunks = {}
    for i = 1, #output, 4096 do chunks[#chunks + 1] = string.char(unpack(output, i, math.min(i + 4095, #output))) end
    local out = table.concat(chunks)
    p16(output, blockOffset + layout.storage - 2, crc16(out, blockOffset, bodyLength))
  end
  local chunks = {}
  for i = 1, #output, 4096 do chunks[#chunks + 1] = string.char(unpack(output, i, math.min(i + 4095, #output))) end
  local result = table.concat(chunks)
  local verified, verifyWhy = Gen4Save.read(result, expected)
  if not verified then return nil, "The staged Gen 4 save failed verification: " .. tostring(verifyWhy) end
  return result
end

function Gen4Save.adapter(id, title, expected)
  return {
    id = id, title = title,
    identify = function(bytes)
      return detect(bytes, expected) and 1 or false
    end,
    read = function(bytes) return Gen4Save.read(bytes, expected) end,
    write = function(bytes, changes) return Gen4Save.write(bytes, changes, expected) end,
  }
end

return Gen4Save
