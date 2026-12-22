-- Gen5Save -- read-only scanner for raw Nintendo DS Gen 5 save images.
-- Supports Black/White and Black 2/White 2 save states in 512 KB images.
-- This module never changes its input. It selects the state with the newest
-- save counter and scans only checksum-valid Pokémon blocks.

local bit = require("bit")
local Pokemon = require("src.save_convert.Gen45Pokemon")
local Gen5Save = {}

local SAVE_SIZE = 0x80000
local BOX_COUNT, BOX_SLOTS = 24, 30
local BOX_BASE, BOX_STRIDE = 0x400, 0x1000
local PARTY_BASE, PARTY_COUNT, PARTY_STRIDE = 0x18E00, 6, 220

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

local function p32(bytes, offset, value)
  value = value % 4294967296
  for i = 0, 3 do bytes[offset + i + 1] = math.floor(value / (256 ^ i)) % 256 end
end

local function replace(bytes, offset, value)
  for i = 1, #value do bytes[offset + i] = value:byte(i) end
end

local function tableSlice(bytes, offset, length)
  local out = {}
  for i = 1, length do out[i] = string.char(bytes[offset + i]) end
  return table.concat(out)
end

local function toString(bytes)
  local chunks = {}
  for i = 1, #bytes, 4096 do
    chunks[#chunks + 1] = string.char(unpack(bytes, i, math.min(i + 4095, #bytes)))
  end
  return table.concat(chunks)
end

local function toHex(value)
  return (value:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

local function fromHex(value)
  if type(value) ~= "string" or #value ~= Pokemon.SIZE * 2 or value:find("[^0-9a-fA-F]") then return nil end
  return (value:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function blockValid(bytes, base, offset, length, checksumOffset, mirrorOffset)
  local endOffset = base + math.max(offset + length, checksumOffset + 2, mirrorOffset + 2)
  if endOffset > #bytes then return false end
  local checksum = crc16(bytes, base + offset, length)
  return checksum == u16(bytes, base + checksumOffset)
    and checksum == u16(bytes, base + mirrorOffset)
end

local function layout(name, root, backup, stateSize)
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
    checksum = 0x19336, mirror = root + 0x34,
  }
  blocks[#blocks + 1] = {
    offset = root, length = stateSize - root - 0x10,
    checksum = root + 0x9A, mirror = root + 0x9A,
  }
  return { name = name, root = root, backup = backup, stateSize = stateSize, blocks = blocks }
end

local LAYOUTS = {
  layout("Black / White", 0x23F00, 0x24000, 0x23F9C),
  layout("Black 2 / White 2", 0x25F00, 0x26000, 0x25F9C),
}

local function scoreState(bytes, base, candidate)
  local score = 0
  for _, block in ipairs(candidate.blocks) do
    if blockValid(bytes, base, block.offset, block.length, block.checksum, block.mirror) then
      score = score + 1
    end
  end
  return score
end

local function counter(bytes, base, candidate)
  local size = u32(bytes, base + candidate.root + 0x90)
  if size ~= candidate.stateSize then return nil end
  return u32(bytes, base + candidate.root + 0x8C)
end

local function newer(a, b)
  local delta = (a - b) % 4294967296
  return delta ~= 0 and delta < 2147483648
end

local function choose(bytes, expected)
  if type(bytes) ~= "string" or #bytes ~= SAVE_SIZE then
    return nil, "Gen 5 support currently expects a 512 KB raw .sav image."
  end
  local best, bestCount, bestScore, conflict
  for _, candidate in ipairs(LAYOUTS) do
    if not expected or candidate.name == expected then
      for _, base in ipairs({0, candidate.backup}) do
        local score = scoreState(bytes, base, candidate)
        local saveCount = counter(bytes, base, candidate)
        if score >= 20 and saveCount ~= nil then
          if bestCount == nil or newer(saveCount, bestCount) then
            best = { layout = candidate, base = base }
            bestCount, bestScore, conflict = saveCount, score, false
          elseif saveCount == bestCount then
            local old = bytes:sub(best.base + 1, best.base + candidate.stateSize)
            local now = bytes:sub(base + 1, base + candidate.stateSize)
            if old ~= now then conflict = true end
          end
        end
      end
    end
  end
  if conflict then return nil, "Two different Gen 5 save states have the same counter; refusing to guess." end
  if not best then return nil, "No valid Black/White or Black 2/White 2 save state was found." end
  return best, nil, bestScore
end

local function toHex(value)
  return (value:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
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
  mon.generation = 5
  mon.recordData, mon.recordFormat = toHex(packed), "pk136"
  mon.location = location
  records[#records + 1] = mon
end

function Gen5Save.read(bytes, expected)
  local selected, why, score = choose(bytes, expected)
  if not selected then return nil, why end
  local base, records, warnings = selected.base, {}, {}
  for box = 0, BOX_COUNT - 1 do
    local block = selected.layout.blocks[box + 2]
    local valid = blockValid(bytes, base, block.offset, block.length, block.checksum, block.mirror)
    if valid then
      local start = base + BOX_BASE + box * BOX_STRIDE
      for slot = 0, BOX_SLOTS - 1 do
        decodeSlot(bytes, start + slot * Pokemon.SIZE, {
          kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1),
        }, records, warnings)
      end
    else
      warnings[#warnings + 1] = ("Skipped Box %d because its save-block checksum is invalid."):format(box + 1)
    end
  end
  local partyBlock = selected.layout.blocks[BOX_COUNT + 2]
  if blockValid(bytes, base, partyBlock.offset, partyBlock.length,
      partyBlock.checksum, partyBlock.mirror) then
    local partyCount = math.min(bytes:byte(base + PARTY_BASE + 5) or 0, PARTY_COUNT)
    for slot = 0, partyCount - 1 do
      local start = base + PARTY_BASE + 8 + slot * PARTY_STRIDE
      decodeSlot(bytes, start, {
        kind = "party", slot = slot + 1, label = ("Party slot %d"):format(slot + 1),
      }, records, warnings)
    end
  else
    warnings[#warnings + 1] = "Skipped the party because its save-block checksum is invalid."
  end
  return {
    generation = 5, title = selected.layout.name, records = records,
    warnings = warnings, validBlocks = score, saveOffset = base, readOnly = true,
  }
end

function Gen5Save.write(bytes, changes, expected)
  local selected, why = choose(bytes, expected)
  if not selected then return nil, why end
  if type(changes) ~= "table" then return nil, "Gen 5 save changes are missing." end
  local output = byteTable(bytes)
  local base, layout = selected.base, selected.layout
  local partyCountIndex = base + PARTY_BASE + 4
  local partyCount = math.min(bytes:byte(partyCountIndex) or 0, PARTY_COUNT)
  local dirtyBoxes, partyChanged = {}, false
  local removals = {}
  for _, item in ipairs(changes.remove or {}) do removals[#removals + 1] = item end
  table.sort(removals, function(a, b)
    local la, lb = a.location or a, b.location or b
    if la.kind == "party" and lb.kind == "party" then return (la.slot or 0) > (lb.slot or 0) end
    return la.kind == "party" and lb.kind ~= "party"
  end)
  for _, item in ipairs(removals) do
    local loc = item.location or item
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not Pokemon.decode(raw) then return nil, "A selected Gen 5 Pokémon has invalid record data." end
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = base + BOX_BASE + ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * Pokemon.SIZE
      if bytes:sub(offset + 1, offset + Pokemon.SIZE) ~= raw then
        return nil, "That Pokémon changed in the Gen 5 save. Reload before moving it."
      end
      replace(output, offset, string.rep("\\0", Pokemon.SIZE))
      dirtyBoxes[loc.box] = true
    elseif loc.kind == "party" and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = base + PARTY_BASE + 8 + (loc.slot - 1) * PARTY_STRIDE
      if bytes:sub(offset + 1, offset + Pokemon.SIZE) ~= raw then
        return nil, "That party Pokémon changed in the Gen 5 save. Reload before moving it."
      end
      for slot = loc.slot - 1, partyCount - 2 do
        local sourceOffset = base + PARTY_BASE + 8 + (slot + 1) * PARTY_STRIDE
        local targetOffset = base + PARTY_BASE + 8 + slot * PARTY_STRIDE
        replace(output, targetOffset, tableSlice(output, sourceOffset, PARTY_STRIDE))
      end
      local lastOffset = base + PARTY_BASE + 8 + (partyCount - 1) * PARTY_STRIDE
      replace(output, lastOffset, string.rep("\\0", PARTY_STRIDE))
      partyCount = partyCount - 1
      output[partyCountIndex] = partyCount
      partyChanged = true
    else
      return nil, "Choose a valid Gen 5 PC or party location."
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
    if target and (target < 1 or target > BOX_COUNT) then return nil, "Choose a valid Gen 5 box." end
    local first = target and (target - 1) * BOX_SLOTS or 0
    local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
    local free
    for slot = first, last do
      local offset = base + BOX_BASE + slot * Pokemon.SIZE
      if not Pokemon.decode(tableSlice(output, offset, Pokemon.SIZE)) then free = offset; break end
    end
    if not free then return nil, target and "The selected Gen 5 box is full." or "Gen 5 storage is full." end
    replace(output, free, raw)
    local box = math.floor((free - (base + BOX_BASE)) / (BOX_SLOTS * Pokemon.SIZE)) + 1
    dirtyBoxes[box] = true
  end
  local working = toString(output)
  local root = layout.blocks[#layout.blocks]
  for box = 1, BOX_COUNT do
    if dirtyBoxes[box] then
      local block = layout.blocks[box + 1]
      local crc = crc16(working, base + block.offset, block.length)
      p16(output, base + block.checksum, crc)
      p16(output, base + block.mirror, crc)
    end
  end
  if partyChanged then
    local block = layout.blocks[BOX_COUNT + 2]
    local crc = crc16(working, base + block.offset, block.length)
    p16(output, base + block.checksum, crc)
    p16(output, base + block.mirror, crc)
  end
  if next(dirtyBoxes) or partyChanged then
    -- Advance the edited state so it wins over its unchanged backup copy.
    -- Without this, the two valid copies have equal counters but different data.
    local counterOffset = base + layout.root + 0x8C
    p32(output, counterOffset, (u32(bytes, counterOffset) + 1) % 4294967296)
    working = toString(output)
    local rootCrc = crc16(working, base + root.offset, root.length)
    p16(output, base + root.checksum, rootCrc)
    p16(output, base + root.mirror, rootCrc)
  end
  local result = toString(output)
  local verified, verifyWhy = Gen5Save.read(result, expected)
  if not verified then return nil, "The staged Gen 5 save failed verification: " .. tostring(verifyWhy) end
  return result
end

function Gen5Save.adapter(id, title, expected)
  return {
    id = id, title = title,
    identify = function(bytes)
      local selected, _, score = choose(bytes, expected)
      return selected and score or false
    end,
    read = function(bytes) return Gen5Save.read(bytes, expected) end,
    write = function(bytes, changes) return Gen5Save.write(bytes, changes, expected) end,
  }
end

return Gen5Save
