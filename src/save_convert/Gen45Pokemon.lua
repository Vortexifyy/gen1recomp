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
    evs = { hp = plain:byte(25), atk = plain:byte(26), def = plain:byte(27),
      spe = plain:byte(28), spa = plain:byte(29), spd = plain:byte(30) },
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
  local details = { heldItem = mon.heldItem, removedMoves = {}, formReset = mon.species == 493 }
  put16(bytes, 11, 0)
  bytes[21] = 70 -- Transfer resets original-trainer friendship.
  for i = 69, 72 do bytes[i] = 0 end -- Clear Gen 4 extended location fields.
  put16(bytes, 129, 30001) -- Poké Transfer met location in Gen 5.
  bytes[133] = bit.band(bytes[133] or 0, 0x80) + math.min(mon.level or 1, 100)
  bytes[135], bytes[136] = 0, 0 -- Clear HGSS-specific record bytes.
  if mon.species == 493 then bytes[65] = bit.band(bytes[65] or 0, 7) end -- Arceus loses plate form.
  if mon.species == 292 then
    bytes[65] = bit.band(bytes[65] or 0, 0xF9) + 4 -- Shedinja is genderless.
  end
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

-- Gen 5 -> Gen 6 transfer. The PK6 layout differs from PK5, and Gen 6
-- uses a 1/16 shiny threshold, so transfer adjusts PID while retaining EC.
function Codec.transferToGen6(input)
  local mon, why = Codec.decode(input)
  if not mon then return nil, why end
  local src = mon.raw
  local dst = {}
  for i = 1, 232 do dst[i] = 0 end
  local function copy(srcOffset, dstOffset, length)
    for i = 0, length - 1 do dst[dstOffset + i + 1] = src:byte(srcOffset + i + 1) or 0 end
  end
  local function put32(offset, value)
    value = value % 4294967296
    for i = 0, 3 do dst[offset + i + 1] = math.floor(value / (256 ^ i)) % 256 end
  end
  local function put16(offset, value)
    dst[offset + 1], dst[offset + 2] = value % 256, math.floor(value / 256) % 256
  end
  local oldPid = u32(src, 1)
  local tid, sid = u16(src, 13), u16(src, 15)
  local transferredPid = oldPid
  local shinyXor = bit.bxor(tid, sid, bit.band(oldPid, 65535), bit.rshift(oldPid, 16))
  if bit.band(shinyXor, 0xFFF8) == 8 then
    transferredPid = oldPid >= 2147483648 and oldPid - 2147483648 or oldPid + 2147483648
  end
  put32(0, oldPid) -- Encryption Constant remains the original PID.
  put16(4, 0)
  copy(8, 8, 12) -- Species, item (cleared below), IDs, and experience.
  put16(10, 0) -- Gen 5 -> 6 transfer drops held items.
  dst[21] = src:byte(22) or 0 -- Ability ID.
  dst[22] = bit.band(src:byte(67) or 0, 1) ~= 0 and 4 or 1 -- Hidden / default ability slot.
  put32(24, transferredPid)
  dst[29] = transferredPid % 25
  dst[30] = src:byte(65) or 0 -- Fateful encounter, gender, and form.
  copy(24, 30, 6) -- EVs, capped to the Gen 6 per-stat limit.
  for offset = 30, 35 do dst[offset + 1] = math.min(dst[offset + 1], 252) end
  copy(30, 36, 6) -- Contest stats.
  dst[43] = src:byte(23) or 0 -- Markings.
  dst[44] = src:byte(131) or 0 -- Pokérus.
  copy(40, 90, 8) -- Moves.
  copy(48, 98, 4) -- Current PP.
  copy(52, 102, 4) -- PP Ups.
  copy(56, 116, 4) -- IVs and egg/nickname flags.
  copy(72, 64, 22) -- Nickname.
  copy(104, 176, 16) -- Original Trainer name.
  dst[203] = 70 -- Transfer resets friendship to base value.
  copy(126, 216, 2) -- Egg location.
  copy(128, 218, 2) -- Met location.
  dst[221] = src:byte(132) or 0 -- Ball.
  dst[222] = src:byte(133) or 0 -- Met level / OT gender.
  dst[224] = src:byte(96) or 0 -- Origin game.
  dst[228] = src:byte(24) or 0 -- Language.
  local plain = toString(dst)
  local encoded, encodeWhy = require("src.save_convert.Gen6Save").encodeRecord(plain)
  if not encoded then return nil, encodeWhy end
  return encoded, { heldItem = mon.heldItem }
end

-- Gen 4 -> Gen 6 follows the same supported two-step path as the games:
-- first normalize through Poké Transfer (Gen 5), then convert to PK6.
function Codec.transferToGen6FromGen4(input)
  local gen5, first = Codec.transferToGen5(input)
  if not gen5 then return nil, first end
  local gen6, second = Codec.transferToGen6(gen5)
  if not gen6 then return nil, second end
  first = type(first) == "table" and first or {}
  first.gen5ToGen6 = type(second) == "table" and second or {}
  return gen6, first
end

-- Custom Gen 5 -> Gen 4 downgrade for Home returns. This is not an
-- official game transfer: reject Gen 5 species and hidden-ability records,
-- drop held items, and remove moves introduced after Gen 4.
function Codec.transferToGen4(input)
  local mon, why = Codec.decode(input)
  if not mon then return nil, why end
  if mon.species > 493 then
    return nil, "This Gen 5 species cannot be stored in a Gen 4 game."
  end
  local bytes = { mon.raw:byte(1, #mon.raw) }
  if bit.band(bytes[67] or 0, 1) ~= 0 then
    return nil, "This Pokémon has a Gen 5 Hidden Ability that Gen 4 cannot store."
  end
  local details = { heldItem = mon.heldItem, removedMoves = {} }
  put16(bytes, 11, 0)
  bytes[21] = 70
  for i = 69, 72 do bytes[i] = 0 end
  -- Clear the Gen 5 Poké Transfer met location; Gen 4 cannot represent it.
  bytes[129], bytes[130] = 0, 0
  local moves, pp = {}, {}
  for slot = 1, 4 do
    local at = 41 + (slot - 1) * 2
    local move = bytes[at] + bytes[at + 1] * 256
    local points = bytes[49 + slot - 1]
    if move >= 468 then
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
