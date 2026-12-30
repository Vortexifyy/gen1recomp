-- Reader and backed-up writer for decrypted Pokémon Let's Go Switch saves.
-- LGPE stores a packed list of 1,000 Gen 7 party-format records in a BEEF
-- save block; party slots are pointers into that list.
local bit = require("bit")
local Experience = require("src.save_convert.Experience")
local Gen7bSave = {}

local SAVE_SIZE, BEEF = 0x100000, 0xB8800
local HEADER, DATA = 0x5A00, 0x5C00
local BLOCK_LEN, SLOT_SIZE, MAX_SLOTS = 0x3F7A0, 0x104, 1000
local EMPTY_POINTER = 1001

local ORDERS = {
  {0,1,2,3},{0,1,3,2},{0,2,1,3},{0,3,1,2},{0,2,3,1},{0,3,2,1},
  {1,0,2,3},{1,0,3,2},{2,0,1,3},{3,0,1,2},{2,0,3,1},{3,0,2,1},
  {1,2,0,3},{1,3,0,2},{2,1,0,3},{3,1,0,2},{2,3,0,1},{3,2,0,1},
  {1,2,3,0},{1,3,2,0},{2,1,3,0},{3,1,2,0},{2,3,1,0},{3,2,1,0},
}

local function u16(s, o)
  local a, b = s:byte(o + 1, o + 2)
  if not b then return nil end
  return a + b * 256
end
local function u32(s, o)
  local a, b, c, d = s:byte(o + 1, o + 4)
  if not d then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end
local function p16(n)
  return string.char(n % 256, math.floor(n / 256) % 256)
end
local function replace(s, offset, value)
  return s:sub(1, offset) .. value .. s:sub(offset + #value + 1)
end
local function toHex(s)
  return (s:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end
local function fromHex(s)
  if type(s) ~= "string" or #s ~= SLOT_SIZE * 2 or s:find("[^0-9a-fA-F]") then return nil end
  return (s:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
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
local function cryptWord(bytes, offset, seed)
  seed = nextSeed(seed)
  local word = bytes[offset + 1] + bytes[offset + 2] * 256
  word = bit.bxor(word, math.floor(seed / 65536))
  bytes[offset + 1], bytes[offset + 2] = word % 256, math.floor(word / 256) % 256
  return seed
end
local function crc16NoInvert(s, offset, length)
  local crc = 0
  for i = offset + 1, offset + length do
    crc = bit.bxor(crc, s:byte(i))
    for _ = 1, 8 do
      if bit.band(crc, 1) ~= 0 then crc = bit.bxor(bit.rshift(crc, 1), 0xA001)
      else crc = bit.rshift(crc, 1) end
    end
  end
  return bit.band(crc, 0xFFFF)
end
local function validSave(bytes)
  if type(bytes) ~= "string" or #bytes ~= SAVE_SIZE then
    return nil, "Expected a decrypted 1 MiB Pokémon Let's Go save file."
  end
  -- Validate the storage block table entry and CRC below rather than relying
  -- only on the textual BEEF marker.
  local info = BEEF + 0x14 + 9 * 8
  local blockLength, blockId = u32(bytes, info), u16(bytes, info + 4)
  local hasBlockInfo = blockLength == BLOCK_LEN and blockId == 9
  if not hasBlockInfo and bytes:sub(info + 1, info + 8) ~= string.rep(string.char(0), 8) then
    return nil, "The Let's Go Pokémon storage block table entry is invalid."
  end
  if hasBlockInfo and crc16NoInvert(bytes, DATA, BLOCK_LEN) ~= u16(bytes, info + 6) then
    return nil, "The Let's Go Pokémon storage checksum is invalid."
  end
  local count = u16(bytes, HEADER + 14)
  if not count or count > MAX_SLOTS then return nil, "The Let's Go Pokémon list count is invalid." end
  return true, hasBlockInfo
end

local function decodeRecord(raw)
  if type(raw) ~= "string" or #raw ~= SLOT_SIZE then return nil end
  local bytes, sum = { raw:byte(1, #raw) }, 0
  local pid = u32(raw, 0)
  if not pid then return nil end

  local seed = pid
  for offset = 8, 230, 2 do seed = cryptWord(bytes, offset, seed) end
  seed = pid
  for offset = 232, 258, 2 do seed = cryptWord(bytes, offset, seed) end

  local order = ORDERS[(math.floor(pid / 8192) % 32) % 24 + 1]
  local current = {0, 1, 2, 3}
  for slot = 1, 3 do
    local desired, found = order[slot], slot
    while current[found] ~= desired do found = found + 1 end
    if found ~= slot then
      local a, b = 9 + (slot - 1) * 56, 9 + (found - 1) * 56
      for j = 0, 55 do bytes[a + j], bytes[b + j] = bytes[b + j], bytes[a + j] end
      current[slot], current[found] = current[found], current[slot]
    end
  end

  for offset = 8, 230, 2 do sum = (sum + bytes[offset + 1] + bytes[offset + 2] * 256) % 65536 end
  local checksum = bytes[7] + bytes[8] * 256
  local species = bytes[9] + bytes[10] * 256
  if checksum ~= sum or species < 1 or species > 809 then return nil end
  local tid, sid = bytes[13] + bytes[14] * 256, bytes[15] + bytes[16] * 256
  local experience = bytes[17] + bytes[18] * 256 + bytes[19] * 65536 + bytes[20] * 16777216
  local otPid = bytes[0x1D] + bytes[0x1E] * 256 + bytes[0x1F] * 65536 + bytes[0x20] * 16777216
  local shinyXor = bit.bxor(tid, sid, bit.band(otPid, 0xFFFF), bit.rshift(otPid, 16))
  return { species = species, experience = experience,
    level = Experience.level(species, experience), isShiny = shinyXor < 16 }
end
Gen7bSave.decodeRecord = decodeRecord

function Gen7bSave.read(bytes)
  local ok, why = validSave(bytes)
  if not ok then return nil, why end
  local count, party = u16(bytes, HEADER + 14), {}
  for slot = 1, 6 do
    local pointer = u16(bytes, HEADER + (slot - 1) * 2)
    if pointer ~= EMPTY_POINTER then
      if pointer >= count then return nil, "A Let's Go party pointer is outside its Pokémon list." end
      party[pointer] = slot
    end
  end

  local records = {}
  for index = 0, count - 1 do
    local raw = bytes:sub(DATA + index * SLOT_SIZE + 1, DATA + (index + 1) * SLOT_SIZE)
    local mon = decodeRecord(raw)
    if not mon then
      return nil, ("Let's Go Pokémon record %d failed its checksum."):format(index + 1)
    end
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pk7b"
      local partySlot = party[index]
      if partySlot then
        mon.location = { kind = "party", slot = partySlot, label = ("Party slot %d"):format(partySlot) }
      else
        mon.location = { kind = "box", box = math.floor(index / 25) + 1,
          slot = index % 25 + 1,
          label = ("Box %d, slot %d"):format(math.floor(index / 25) + 1, index % 25 + 1) }
      end
      records[#records + 1] = mon
    end
  end
  return { generation = 7, title = "Pokémon: Let's Go, Pikachu! / Let's Go, Eevee!",
    records = records, warnings = {}, readOnly = false }
end

local function partyPointers(bytes)
  local out = {}
  for slot = 1, 6 do out[slot] = u16(bytes, HEADER + (slot - 1) * 2) end
  return out
end

function Gen7bSave.write(bytes, changes)
  local valid, why = Gen7bSave.read(bytes)
  if not valid then return nil, why end
  if type(changes) ~= "table" then return nil, "Let's Go save changes are missing." end
  local out, count = bytes, u16(bytes, HEADER + 14)
  local removals = {}
  for _, item in ipairs(changes.remove or {}) do removals[#removals + 1] = item end
  local function indexOf(item, image)
    local loc = item.location or {}
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= 40 and loc.slot >= 1 and loc.slot <= 25 then
      return (loc.box - 1) * 25 + loc.slot - 1
    elseif loc.kind == "party" and type(loc.slot) == "number" and loc.slot >= 1 and loc.slot <= 6 then
      local raw = fromHex(item.recordData or item.record_data or "")
      local count = u16(image, HEADER + 14)
      if raw and count then
        for slot = 1, 6 do
          local pointer = u16(image, HEADER + (slot - 1) * 2)
          if pointer < count
              and image:sub(DATA + pointer * SLOT_SIZE + 1, DATA + (pointer + 1) * SLOT_SIZE) == raw then
            return pointer
          end
        end
      end
      return u16(image, HEADER + (loc.slot - 1) * 2)
    end
  end
  table.sort(removals, function(a, b)
    return (indexOf(a, bytes) or -1) > (indexOf(b, bytes) or -1)
  end)
  for _, item in ipairs(removals) do
    local index = indexOf(item, out)
    local raw = fromHex(item.recordData or item.record_data or "")
    if not index or index >= count or not raw
        or out:sub(DATA + index * SLOT_SIZE + 1, DATA + (index + 1) * SLOT_SIZE) ~= raw then
      return nil, "A selected Let's Go Pokémon changed or has an invalid storage location. Rescan the save."
    end
    local pointers = partyPointers(out)
    local removedPartySlot
    for slot = 1, 6 do
      if pointers[slot] == index then removedPartySlot = slot; break end
    end
    local loc = item.location or {}
    if loc.kind == "party" and not removedPartySlot then
      return nil, "The selected Let's Go party Pokémon moved. Rescan the save."
    end
    if loc.kind == "box" and removedPartySlot then
      return nil, "That Pokémon is in the Let's Go party. Rescan the save."
    end
    if removedPartySlot then
      for slot = removedPartySlot, 5 do pointers[slot] = pointers[slot + 1] end
      pointers[6] = EMPTY_POINTER
    end
    for slot = 1, 6 do if pointers[slot] ~= EMPTY_POINTER and pointers[slot] > index then pointers[slot] = pointers[slot] - 1 end end

    local starter = u16(out, HEADER + 12)
    if starter == index then starter = EMPTY_POINTER elseif starter ~= EMPTY_POINTER and starter > index then starter = starter - 1 end
    local tail = out:sub(DATA + (index + 1) * SLOT_SIZE + 1, DATA + count * SLOT_SIZE)
    out = replace(out, DATA + index * SLOT_SIZE, tail .. string.rep("\0", SLOT_SIZE))
    for slot = 1, 6 do out = replace(out, HEADER + (slot - 1) * 2, p16(pointers[slot])) end
    out = replace(out, HEADER + 12, p16(starter))
    count = count - 1
    out = replace(out, HEADER + 14, p16(count))
  end

  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not decodeRecord(raw) then return nil, "Only valid Let's Go Gen 7 Pokémon records can move into this save." end
    local location = item.location or {}
    if location.kind == "party" then
      return nil, "Move Pokémon into the Let's Go PC; party placement is not supported."
    end
    if count >= MAX_SLOTS then return nil, "Let's Go storage is full." end
    if location.box ~= nil then
      if type(location.box) ~= "number" or location.box < 1 or location.box > 40
          or location.box ~= math.floor(location.box) then
        return nil, "Choose a valid Let's Go PC box."
      end
      local first = (location.box - 1) * 25
      if count < first or count >= first + 25 then
        return nil, "Let's Go storage is packed. Choose the next box with an open slot."
      end
    end
    out = replace(out, DATA + count * SLOT_SIZE, raw)
    count = count + 1
    out = replace(out, HEADER + 14, p16(count))
  end

  local info = BEEF + 0x14 + 9 * 8
  if u32(out, info) == BLOCK_LEN and u16(out, info + 4) == 9 then
    out = replace(out, info + 6, p16(crc16NoInvert(out, DATA, BLOCK_LEN)))
  end
  local checked, checkWhy = Gen7bSave.read(out)
  if not checked then return nil, "The staged Let's Go save failed verification: " .. tostring(checkWhy) end
  return out
end

function Gen7bSave.adapter(id, title)
  return {
    id = id, title = title,
    identify = function(bytes) return Gen7bSave.read(bytes) and 1 or false end,
    read = Gen7bSave.read,
    write = Gen7bSave.write,
  }
end

return Gen7bSave
