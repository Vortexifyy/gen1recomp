-- Gen6Save -- read-only Omega Ruby / Alpha Sapphire save reader.
-- Input is an unencrypted 0x76000 save export. Only checksum-validated
-- party/storage blocks are inspected; the input is never modified.
local bit = require("bit")
local Gen6Save = {}
local Experience = require("src.save_convert.Experience")

local LAYOUTS = {
  xy = { size = 0x65600, partyBase = 0x14200, boxBase = 0x22600, boxBlock = 53, title = "X / Y" },
  oras = { size = 0x76000, partyBase = 0x14200, boxBase = 0x33000, boxBlock = 56, title = "Omega Ruby / Alpha Sapphire" },
}
local PARTY_SIZE, PARTY_STRIDE = 6, 260
local BOX_COUNT, BOX_SLOTS, BOX_STRIDE = 31, 30, 30 * 232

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
  if type(value) ~= "string" or #value ~= 232 * 2 or value:find("[^0-9a-fA-F]") then return nil end
  return (value:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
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
  local experience = u32(plain, 16)
  pid = u32(plain, 24)
  return {
    generation = 6,
    species = species,
    experience = experience,
    level = Experience.level(species, experience),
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

function Gen6Save.read(bytes, variant)
  local layout = LAYOUTS[variant or "oras"]
  if type(bytes) ~= "string" or not layout or #bytes ~= layout.size then
    return nil, "This Gen 6 adapter received an unsupported save size or game profile."
  end
  local PARTY_BASE, BOX_BASE = layout.partyBase, layout.boxBase
  local infoBase = #bytes - 0x200
  if bytes:sub(infoBase + 0x11, infoBase + 0x14) ~= "FEEB" then
    return nil, "No Gen 6 BEEF block table found; this may be encrypted or unsupported."
  end
  if not validBlock(bytes, 18, PARTY_BASE, 0x61C) then
    return nil, ("The %s party block checksum is invalid."):format(layout.title)
  end
  if not validBlock(bytes, layout.boxBlock, BOX_BASE, 0x34AD0) then
    return nil, ("The %s storage block checksum is invalid."):format(layout.title)
  end

  local records = {}
  for box = 0, BOX_COUNT - 1 do
    for slot = 0, BOX_SLOTS - 1 do
      local offset = BOX_BASE + box * BOX_STRIDE + slot * 232
      local mon = decryptRecord(bytes:sub(offset + 1, offset + 232))
      if mon then
        mon.recordData, mon.recordFormat = toHex(mon.encrypted), "pk6"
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
      mon.recordData, mon.recordFormat = toHex(mon.encrypted), "pk6"
      mon.location = { kind = "party", slot = slot + 1,
        label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return {
    generation = 6, title = layout.title, records = records,
    warnings = {},
  }
end

function Gen6Save.write(bytes, changes, variant)
  local layout = LAYOUTS[variant or "oras"]
  local valid, why = Gen6Save.read(bytes, variant)
  if not valid then return nil, why end
  if type(changes) ~= "table" then return nil, "Gen 6 save changes are missing." end
  local PARTY_BASE, BOX_BASE = layout.partyBase, layout.boxBase
  local output = byteTable(bytes)
  local boxData, partyData = output, output
  local partyCountOffset = PARTY_BASE + PARTY_SIZE * PARTY_STRIDE
  local partyCount = math.min(bytes:byte(partyCountOffset + 1) or 0, PARTY_SIZE)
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
    if not raw then return nil, "A selected Gen 6 Pokémon has invalid record data." end
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = BOX_BASE + ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * 232
      if bytes:sub(offset + 1, offset + 232) ~= raw then
        return nil, ("That Pokémon changed in the %s save. Reload before moving it."):format(layout.title)
      end
      replace(boxData, offset, string.rep(string.char(0), 232))
    elseif loc.kind == "party" and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = PARTY_BASE + (loc.slot - 1) * PARTY_STRIDE
      if bytes:sub(offset + 1, offset + 232) ~= raw then
        return nil, ("That party Pokémon changed in the %s save. Reload before moving it."):format(layout.title)
      end
      for slot = loc.slot - 1, partyCount - 2 do
        local sourceOffset = PARTY_BASE + (slot + 1) * PARTY_STRIDE
        local targetOffset = PARTY_BASE + slot * PARTY_STRIDE
        replace(partyData, targetOffset, tableSlice(partyData, sourceOffset, PARTY_STRIDE))
      end
      local lastOffset = PARTY_BASE + (partyCount - 1) * PARTY_STRIDE
      replace(partyData, lastOffset, string.rep(string.char(0), PARTY_STRIDE))
      partyCount = partyCount - 1
      partyData[partyCountOffset + 1] = partyCount
    else
      return nil, ("Choose a valid %s PC or party location."):format(layout.title)
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not decryptRecord(raw) then
      return nil, ("Only valid Gen 6 Pokémon records can be moved into %s."):format(layout.title)
    end
    local loc = item.location or {}
    if loc.kind == "party" then
      return nil, ("Move Pokémon into a %s PC box; party placement is not supported yet."):format(layout.title)
    end
    local target = type(loc.box) == "number" and loc.box or nil
    if target and (target < 1 or target > BOX_COUNT) then return nil, ("Choose a valid %s box."):format(layout.title) end
    local first = target and ((target - 1) * BOX_SLOTS) or 0
    local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
    local free
    for slot = first, last do
      local offset = BOX_BASE + slot * 232
      if not decryptRecord(tableSlice(boxData, offset, 232)) then free = offset; break end
    end
    if not free then return nil, target and ("The selected %s box is full."):format(layout.title) or (layout.title .. " storage is full.") end
    replace(boxData, free, raw)
  end
  local partyInfo = #bytes - 0x200 + 0x14 + 18 * 8
  local boxInfo = #bytes - 0x200 + 0x14 + layout.boxBlock * 8
  local out = toString(output)
  local partyCrc = crc16(out, PARTY_BASE, 0x61C)
  local boxCrc = crc16(out, BOX_BASE, 0x34AD0)
  p16(output, partyInfo + 6, partyCrc)
  p16(output, boxInfo + 6, boxCrc)
  out = toString(output)
  local checked, checkWhy = Gen6Save.read(out, variant)
  if not checked then return nil, ("The staged %s save failed verification: "):format(layout.title) .. tostring(checkWhy) end
  return out
end

Gen6Save.decodeRecord = decryptRecord

-- Encode a decrypted PK6 storage record using the Gen 6 encryption constant,
-- block permutation, and checksum rules.
function Gen6Save.encodeRecord(plain)
  if type(plain) ~= "string" or #plain ~= 232 then
    return nil, "A Gen 6 Pokémon record must be 232 bytes."
  end
  local bytes = byteTable(plain)
  local sum = checksum(plain)
  p16(bytes, 6, sum)
  local ec = u32(plain, 0)
  local index = (math.floor(ec / 8192) % 32) % 24 + 1
  local order = ORDERS[index]
  local inverse = {}
  for slot = 1, 4 do inverse[order[slot] + 1] = slot - 1 end
  local current = {0, 1, 2, 3}
  for slot = 1, 3 do
    local desired, found = inverse[slot], slot
    while current[found] ~= desired do found = found + 1 end
    if found ~= slot then
      for k = 0, 55 do
        local a, b = 9 + (slot - 1) * 56 + k, 9 + (found - 1) * 56 + k
        bytes[a], bytes[b] = bytes[b], bytes[a]
      end
      current[slot], current[found] = current[found], current[slot]
    end
  end
  local seed = ec
  for offset = 8, 230, 2 do
    seed = nextSeed(seed)
    local value = bit.bxor(bytes[offset + 1] + bytes[offset + 2] * 256,
      math.floor(seed / 65536))
    bytes[offset + 1], bytes[offset + 2] = value % 256, math.floor(value / 256) % 256
  end
  local encrypted = toString(bytes)
  if not decryptRecord(encrypted) then return nil, "The encoded Gen 6 Pokémon record failed verification." end
  return encrypted
end

function Gen6Save.adapter(id, title, variant)
  return {
    id = id, title = title,
    identify = function(bytes)
      return Gen6Save.read(bytes, variant) and 1 or false
    end,
    read = function(bytes) return Gen6Save.read(bytes, variant) end,
    write = function(bytes, changes) return Gen6Save.write(bytes, changes, variant) end,
  }
end

return Gen6Save
