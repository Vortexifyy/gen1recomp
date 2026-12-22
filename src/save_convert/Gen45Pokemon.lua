-- Gen45Pokemon -- stored Pokémon record codec shared by DS generations 4 and 5.
-- Input/output is one 136-byte box record, not a complete .sav container.
-- Save-container adapters are responsible for locating records and validating
-- the title-specific save blocks before calling this module.

local bit = require("bit")
local Codec = { SIZE = 136 }
local Experience = require("src.save_convert.Experience")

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

-- Exact 32-bit LCG arithmetic using 16-bit limbs, avoiding double precision
-- loss in Lua 5.1 when multiplying two 32-bit values.
local function nextSeed(seed)
  local lo, hi = seed % 65536, math.floor(seed / 65536)
  local product = lo * 0x4E6D
  local nextLo = product % 65536
  local nextHi = (hi * 0x4E6D + lo * 0x41C6 + math.floor(product / 65536)) % 65536
  nextLo = nextLo + 0x6073
  if nextLo >= 65536 then nextLo, nextHi = nextLo - 65536, (nextHi + 1) % 65536 end
  return nextHi * 65536 + nextLo
end

local function crypt(bytes, offset, length, seed)
  for at = offset, offset + length - 1, 2 do
    seed = nextSeed(seed)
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

local function shuffleIndex(pid)
  return (math.floor(pid / 8192) % 32) % 24 + 1
end

local function decrypt(bytes)
  local s = toString(bytes)
  local pid, seed = u32(s, 1), u16(s, 7)
  crypt(bytes, 9, 128, seed)
  shuffle(bytes, shuffleIndex(pid))
end

local function encrypt(bytes)
  local s = toString(bytes)
  local pid, seed = u32(s, 1), u16(s, 7)
  shuffle(bytes, INVERSE[shuffleIndex(pid)])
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
  local experience = u32(plain, 17)
  local iv = u32(plain, 57)
  return {
    species = species, heldItem = u16(plain, 11),
    personality = pid, otId = tid, otSecretId = sid, experience = experience,
    level = Experience.level(species, experience),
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

-- Gen 4 -> Gen 5 is a one-way transfer. Preserve the shared encrypted record
-- fields, but remove the held item before writing the PK5 into a Gen 5 save.
function Codec.transferToGen5(input)
  local mon, why = Codec.decode(input)
  if not mon then return nil, why end
  local bytes = { mon.raw:byte(1, #mon.raw) }
  local details = { heldItem = mon.heldItem, removedMoves = {} }
  put16(bytes, 11, 0)
  -- Gen 4 HMs cannot pass through the Gen 5 Transfer Lab.
  local blocked = { [15] = true, [19] = true, [57] = true, [70] = true,
    [127] = true, [249] = true, [250] = true, [431] = true, [432] = true }
  local moves, pp = {}, {}
  for slot = 1, 4 do
    local at = 41 + (slot - 1) * 2
    local move = bytes[at] + bytes[at + 1] * 256
    local points = bytes[49 + slot - 1]
    if move ~= 0 and blocked[move] then
      details.removedMoves[#details.removedMoves + 1] = move
    else
      moves[#moves + 1], pp[#pp + 1] = move, points
    end
  end
  for slot = 1, 4 do
    local move, points = moves[slot] or 0, pp[slot] or 0
    local at = 41 + (slot - 1) * 2
    bytes[at], bytes[at + 1] = move % 256, math.floor(move / 256)
    bytes[49 + slot - 1] = points
  end
  return Codec.encode(toString(bytes)), details
end

function Codec.checksumValid(plain)
  return type(plain) == "string" and isValid(plain)
end

return Codec
