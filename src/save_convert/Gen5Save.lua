-- Gen5Save -- read-only scanner for decrypted Nintendo DS Gen 5 save images.
-- Supports the 0x80000 raw save image used by Black/White and Black 2/White 2.
-- This module never changes its input. It scans only the selected valid copy.

local Pokemon = require("src.save_convert.Gen45Pokemon")
local Gen5Save = {}

local PARTITION = 0x40000
local SAVE_SIZE = 0x80000
local BOX_COUNT = 24
local BOX_SLOTS = 30
local BOX_BASE = 0x400
local BOX_STRIDE = 0x1000
local PARTY_BASE = 0x18E00
local PARTY_COUNT = 6
local PARTY_STRIDE = 220

local function u16(bytes, offset)
  local a, b = bytes:byte(offset + 1, offset + 2)
  return a + b * 256
end

local function crc16(bytes, offset, length)
  local top, bot = 0xFF, 0xFF
  for i = offset + 1, offset + length do
    local x = bit and 0 or 0 -- placeholder removed below
    local value = bytes:byte(i)
    x = bit32 and bit32.bxor(value, top) or (value + top) % 256
    x = bit32 and bit32.bxor(x, math.floor(x / 16)) or (x + math.floor(x / 16)) % 256
    top = (bot + math.floor(x / 8) + x * 16) % 256
    bot = (x + x * 32) % 256
  end
  return top * 256 + bot
end

local function blockValid(bytes, base, offset, length, checksumOffset, mirrorOffset)
  local endOffset = base + math.max(offset + length, checksumOffset + 2, mirrorOffset + 2)
  if endOffset > #bytes then return false end
  local checksum = crc16(bytes, base + offset, length)
  return checksum == u16(bytes, base + checksumOffset)
    and checksum == u16(bytes, base + mirrorOffset)
end

local function layout(name, root, partyChecksumOffset)
  local blocks = {
    { offset = 0, length = 0x3E0, checksum = 0x3E2, mirror = root },
  }
  for box = 0, BOX_COUNT - 1 do
    local offset = BOX_BASE + box * BOX_STRIDE
    blocks[#blocks + 1] = {
      offset = offset, length = 0x0FF0,
      checksum = offset + 0x0FF2, mirror = root + (box + 1) * 2,
    }
  end
  blocks[#blocks + 1] = {
    offset = PARTY_BASE, length = 0x0534,
    checksum = 0x19336, mirror = partyChecksumOffset,
  }
  return { name = name, root = root, blocks = blocks }
end

local LAYOUTS = {
  layout("Black / White", 0x23F00, 0x23F34),
  layout("Black 2 / White 2", 0x25F00, 0x25F34),
}

local function scorePartition(bytes, base, candidate)
  local score = 0
  for _, block in ipairs(candidate.blocks) do
    if blockValid(bytes, base, block.offset, block.length, block.checksum, block.mirror) then
      score = score + 1
    end
  end
  return score
end

local function choose(bytes, expected)
  if type(bytes) ~= "string" or #bytes ~= SAVE_SIZE then
    return nil, "Gen 5 support currently expects a 512 KB raw .sav image."
  end
  local best, bestScore, tied
  for _, candidate in ipairs(LAYOUTS) do
    if not expected or candidate.name == expected then
      for _, base in ipairs({0, PARTITION}) do
        local score = scorePartition(bytes, base, candidate)
        if score >= 20 then
          if bestScore == nil or score > bestScore then
            best, bestScore, tied = { layout = candidate, base = base }, score, false
          elseif score == bestScore then
            local old = bytes:sub(best.base + 1, best.base + 0x26000)
            local now = bytes:sub(base + 1, base + 0x26000)
            if old ~= now then tied = true end
          end
        end
      end
    end
  end
  if tied then return nil, "Both Gen 5 save copies appear valid but differ; refusing to guess which is current." end
  if not best then return nil, "No valid Black/White or Black 2/White 2 save blocks were found." end
  return best, nil, bestScore
end

local function decodeSlot(bytes, offset, size, records, location, warnings)
  local packed = bytes:sub(offset + 1, offset + Pokemon.SIZE)
  if #packed ~= Pokemon.SIZE then
    warnings[#warnings + 1] = "A Pokémon slot extends beyond the save image."
    return
  end
  if packed:find("[^%z]") == nil then return end
  local mon, why = Pokemon.decode(packed)
  if not mon then
    if why ~= "This storage slot is empty." then
      warnings[#warnings + 1] = ("Unreadable Pokémon at %s: %s"):format(location.label, tostring(why))
    end
    return
  end
  mon.generation = 5
  mon.location = location
  mon.recordSize = size
  records[#records + 1] = mon
end

function Gen5Save.read(bytes, expected)
  local selected, why, score = choose(bytes, expected)
  if not selected then return nil, why end
  local base, records, warnings = selected.base, {}, {}
  for box = 0, BOX_COUNT - 1 do
    local start = base + BOX_BASE + box * BOX_STRIDE
    for slot = 0, BOX_SLOTS - 1 do
      decodeSlot(bytes, start + slot * Pokemon.SIZE, Pokemon.SIZE, records,
        { kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1) }, warnings)
    end
  end
  local partyCount = math.min(bytes:byte(base + PARTY_BASE + 5) or 0, PARTY_COUNT)
  for slot = 0, partyCount - 1 do
    local start = base + PARTY_BASE + 8 + slot * PARTY_STRIDE
    decodeSlot(bytes, start, PARTY_STRIDE, records,
      { kind = "party", slot = slot + 1, label = ("Party slot %d"):format(slot + 1) }, warnings)
  end
  return {
    generation = 5,
    title = selected.layout.name,
    records = records,
    warnings = warnings,
    validBlocks = score,
    saveOffset = base,
    readOnly = true,
  }
end

function Gen5Save.adapter(id, title, expected)
  return {
    id = id, title = title,
    identify = function(bytes)
      local selected, _, score = choose(bytes, expected)
      return selected and score or false
    end,
    read = function(bytes) return Gen5Save.read(bytes, expected) end,
  }
end

return Gen5Save
