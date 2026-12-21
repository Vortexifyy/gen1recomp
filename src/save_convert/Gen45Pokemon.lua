-- Gen45Pokemon -- stored Pokémon record codec shared by DS generations 4 and 5.
-- Input/output is one 136-byte box record, not a complete .sav container.
-- Save-container adapters are responsible for locating records and validating
-- the title-specific save blocks before calling this module.

local bit = require("bit")
local Codec = { SIZE = 136 }

local ORDER = {
  {0,1,2,3}, {0,1,3,2}, {0,2,1,3}, {0,3,1,2},
  {0,2,3,1}, {0,3,2,1}, {1,0,2,3}, {1,0,3,2},
  {2,0,1,3}, {3,0,1,2}, {2,0,3,1}, {3,0,2,1},
  {1,2,0,3}, {1,3,0,2}, {2,1,0,3}, {3,1,0,2},
  {2,3,0,1}, {3,2,0,1}, {1,2,3,0}, {1,3,2,0},
  {2,1,3,0}, {3,1,2,0}, {2,3,1,0}, {3,2,1,0},
}
local INVERSE = {}
for i, order in ipairs(ORDER) do
  local inv = {}
  for slot = 1, 4 do inv[order[slot] + 1] = slot - 1 end
  for j, candidate in ipairs(ORDER) do
    if candidate[1] == inv[1] and candidate[2] == inv[2]
        and candidate[3] == inv[3] and candidate[4] == inv[4] then
      INVERSE[i] = j
      break
    end
  end
end

local function u16(s, at)
  local a, b = s:byte(at, at + 1)
  return a + b * 256
end

local function u32(s, at)
  local a, b, c, d = s:byte(at, at + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

local function put16(bytes, at, value)
  value = value % 65536
  bytes[at] = value % 256
  bytes[at + 1] = math.floor(value / 256)
end

local function put32(bytes, at, value)
  value = value % 4294967296
  for i = 0, 3 do bytes[at + i] = math.floor(value / (256 ^ i)) % 256 end
end

local function toString(bytes)
  local chunks = {}
  for i = 1, #bytes, 4096 do
    chunks[#chunks + 1] = string.char(unpack(bytes, i, math.min(i + 4095, #bytes)))
  end
  return table.concat(chunks)
end

local function checksum(s)
  local sum = 0
  for at = 9, 136, 2 do sum = (sum + u16(s, at)) % 65536 end
  return sum
end

local function crypt(bytes, offset, length, seed)
  seed = seed % 4294967296
  for at = offset, offset + length - 1, 2 do
    seed = (seed * 0x41C64E6D + 0x6073) % 4294967296
    local value = bytes[at] + bytes[at + 1] * 256
    value = bit.bxor(value, math.floor(seed / 65536))
    bytes[at], bytes[at + 1] = value % 256, math.floor(value / 256) % 256
  end
end

local function shuffle(bytes, index)
  local order = ORDER[index]
  local current = {0, 1, 2, 3}
  for slot = 1, 3 do
    local desired, found = order[slot], slot
    while current[found] ~= desired do found = found + 1 end
    if found ~= slot then
      for k = 0, 31 do
        local a, b = 9 + (slot - 1) * 32 + k, 9 + (found - 1) * 32 + k
        bytes[a], bytes[b] = bytes[b], bytes[a]
      end
      current[slot], current[found] = current[found], current[slot]
    end
  end
end

local function decrypt(bytes)
  local pid, seed = u32(toString(bytes), 1), u16(toString(bytes), 7)
  local orderIndex = math.floor(pid / 8192) % 32
  orderIndex = (orderIndex % 24) + 1
  crypt(bytes, 9, 128, seed)
  shuffle(bytes, orderIndex)
end

local function encrypt(bytes)
  local s = toString(bytes)
  local pid, seed = u32(s, 1), u16(s, 7)
  local orderIndex = (math.floor(pid / 8192) % 32) + 1
  orderIndex = (orderIndex - 1) % 24 + 1
  shuffle(bytes, INVERSE[orderIndex])
  crypt(bytes, 9, 128, seed)
end

local function isValid(s)
  return #s == Codec.SIZE and u16(s, 7) == checksum(s)
end

function Codec.decode(input)
  if type(input) ~= "string" or #input ~= Codec.SIZE then
    return nil, "A Gen 4/5 stored Pokémon record must be 136 bytes."
  end
  local plain = input
  if not isValid(plain) then
    local bytes = { input:byte(1, #input) }
    decrypt(bytes)
    plain = toString(bytes)
  end
  if not isValid(plain) then return nil, "The Pokémon record checksum is invalid." end
  local species = u16(plain, 9)
  if species == 0 then return nil, "This storage slot is empty." end
  local pid, tid, sid = u32(plain, 1), u16(plain, 13), u16(plain, 15)
  local iv = u32(plain, 57)
  return {
    generation = nil, species = species, heldItem = u16(plain, 11),
    personality = pid, otId = tid, otSecretId = sid, experience = u32(plain, 17),
    moves = {u16(plain, 41), u16(plain, 43), u16(plain, 45), u16(plain, 47)},
    ivs = { hp = bit.band(iv, 31), atk = bit.band(bit.rshift(iv, 5), 31),
      def = bit.band(bit.rshift(iv, 10), 31), spe = bit.band(bit.rshift(iv, 15), 31),
      spa = bit.band(bit.rshift(iv, 20), 31), spd = bit.band(bit.rshift(iv, 25), 31) },
    isEgg = bit.band(bit.rshift(iv, 30), 1) == 1,
    isShiny = bit.bxor(tid, sid, bit.band(pid, 65535), bit.rshift(pid, 16)) < 8,
    checksum = u16(plain, 7), raw = plain,
  }
end

function Codec.encode(plain)
  if type(plain) ~= "string" or #plain ~= Codec.SIZE then
    return nil, "A Gen 4/5 stored Pokémon record must be 136 bytes."
  end
  local bytes = { plain:byte(1, #plain) }
  put16(bytes, 7, checksum(plain))
  encrypt(bytes)
  return toString(bytes)
end

function Codec.checksumValid(plain)
  return type(plain) == "string" and isValid(plain)
end

return Codec
