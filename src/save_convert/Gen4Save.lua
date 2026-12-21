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

function Gen4Save.adapter(id, title, expected)
  return {
    id = id, title = title,
    identify = function(bytes)
      return detect(bytes, expected) and 1 or false
    end,
    read = function(bytes) return Gen4Save.read(bytes, expected) end,
  }
end

return Gen4Save
