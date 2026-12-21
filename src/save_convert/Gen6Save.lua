-- Gen6Save -- read-only Omega Ruby / Alpha Sapphire save reader.
-- Input is an unencrypted 0x76000 save export. Only checksum-validated
-- party/storage blocks are inspected; the input is never modified.
local bit = require("bit")
local Gen6Save = {}

local SAVE_SIZE = 0x76000
local PARTY_BASE, PARTY_SIZE, PARTY_STRIDE = 0x14200, 6, 260
local BOX_BASE, BOX_COUNT, BOX_SLOTS, BOX_STRIDE = 0x33000, 31, 30, 30 * 232

local ORDERS = {
  {0,1,2,3}, {0,1,3,2}, {0,2,1,3}, {0,3,1,2},
  {0,2,3,1}, {0,3,2,1}, {1,0,2,3}, {1,0,3,2},
  {2,0,1,3}, {3,0,1,2}, {2,0,3,1}, {3,0,2,1},
  {1,2,0,3}, {1,3,0,2}, {2,1,0,3}, {3,1,0,2},
  {2,3,0,1}, {3,2,0,1}, {1,2,3,0}, {1,3,2,0},
  {2,1,3,0}, {3,1,2,0}, {2,3,1,0}, {3,2,1,0},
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

local function nextSeed(seed)
  local lo, hi = seed % 65536, math.floor(seed / 65536)
  local product = lo * 0x4E6D
  local nextLo = product % 65536
  local nextHi = (hi * 0x4E6D + lo * 0x41C6 + math.floor(product / 65536)) % 65536
  nextLo = nextLo + 0x6073
  if nextLo >= 65536 then nextLo, nextHi = nextLo - 65536, (nextHi + 1) % 65536 end
  return nextHi * 65536 + nextLo
end

local function toString(bytes)
  local chunks = {}
  for i = 1, #bytes, 4096 do
    chunks[#chunks + 1] = string.char(unpack(bytes, i, math.min(i + 4095, #bytes)))
  end
  return table.concat(chunks)
end

local function checksum(bytes)
  local sum = 0
  for offset = 8, 230, 2 do sum = (sum + u16(bytes, offset)) % 65536 end
  return sum
end

local function decryptRecord(input)
  if type(input) ~= "string" or #input ~= 232 or input:find("[^%z]") == nil then return nil end
  local bytes = { input:byte(1, #input) }
  local pid, seed = u32(input, 0), u32(input, 0)
  for offset = 8, 230, 2 do
    seed = nextSeed(seed)
    local value = bit.bxor(bytes[offset + 1] + bytes[offset + 2] * 256,
      math.floor(seed / 65536))
    bytes[offset + 1], bytes[offset + 2] = value % 256, math.floor(value / 256) % 256
  end
  local order = ORDERS[(math.floor(pid / 8192) % 32) % 24 + 1]
  local current = {0, 1, 2, 3}
  for slot = 1, 3 do
    local desired, found = order[slot], slot
    while current[found] ~= desired do found = found + 1 end
    if found ~= slot then
      for k = 0, 55 do
        local a, b = 9 + (slot - 1) * 56 + k, 9 + (found - 1) * 56 + k
        bytes[a], bytes[b] = bytes[b], bytes[a]
      end
      current[slot], current[found] = current[found], current[slot]
    end
  end
  local plain = toString(bytes)
  if u16(plain, 6) ~= checksum(plain) then return nil end
  local species = u16(plain, 8)
  if species < 1 or species > 721 then return nil end
  local tid, sid = u16(plain, 12), u16(plain, 14)
  pid = u32(plain, 24)
  return {
    generation = 6,
    species = species,
    personality = pid,
    otId = tid,
    otSecretId = sid,
    isShiny = bit.bxor(tid, sid, bit.band(pid, 0xFFFF), bit.rshift(pid, 16)) < 16,
    raw = plain,
    encrypted = input,
  }
end

local function validBlock(bytes, blockId, offset, length)
  local infoBase = #bytes - 0x200
  local info = infoBase + 0x14 + blockId * 8
  if info + 8 > #bytes or offset + length > #bytes then return false end
  if u32(bytes, info) ~= length or u16(bytes, info + 4) ~= blockId then return false end
  return crc16(bytes, offset, length) == u16(bytes, info + 6)
end

function Gen6Save.read(bytes)
  if type(bytes) ~= "string" or #bytes ~= SAVE_SIZE then
    return nil, "Omega Ruby / Alpha Sapphire support expects a 0x76000 decrypted save."
  end
  local infoBase = #bytes - 0x200
  if bytes:sub(infoBase + 0x11, infoBase + 0x14) ~= "FEEB" then
    return nil, "No Gen 6 BEEF block table found; this may be encrypted or unsupported."
  end
  if not validBlock(bytes, 18, PARTY_BASE, 0x61C) then
    return nil, "The ORAS party block checksum is invalid."
  end
  if not validBlock(bytes, 56, BOX_BASE, 0x34AD0) then
    return nil, "The ORAS storage block checksum is invalid."
  end

  local records = {}
  for box = 0, BOX_COUNT - 1 do
    for slot = 0, BOX_SLOTS - 1 do
      local offset = BOX_BASE + box * BOX_STRIDE + slot * 232
      local mon = decryptRecord(bytes:sub(offset + 1, offset + 232))
      if mon then
        mon.location = { kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1) }
        records[#records + 1] = mon
      end
    end
  end
  local count = math.min(bytes:byte(PARTY_BASE + PARTY_SIZE * PARTY_STRIDE + 1) or 0, PARTY_SIZE)
  for slot = 0, count - 1 do
    local offset = PARTY_BASE + slot * PARTY_STRIDE
    local mon = decryptRecord(bytes:sub(offset + 1, offset + 232))
    if mon then
      mon.location = { kind = "party", slot = slot + 1,
        label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return {
    generation = 6, title = "Omega Ruby / Alpha Sapphire", records = records,
    warnings = {}, readOnly = true,
  }
end

function Gen6Save.adapter(id, title)
  return {
    id = id, title = title,
    identify = function(bytes)
      return Gen6Save.read(bytes) and 1 or false
    end,
    read = Gen6Save.read,
  }
end

return Gen6Save
