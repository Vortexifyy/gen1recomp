-- Gen7Save -- reader and backed-up writer for decrypted Sun/Moon and
-- Ultra Sun/Ultra Moon save exports. Only validated party and storage blocks
-- are read or rewritten.
local bit = require("bit")
local Experience = require("src.save_convert.Experience")
local Gen7bSave = require("src.save_convert.Gen7bSave")
local Gen7Save = {}

local LAYOUTS = {
  sm = { size = 0x6BE00, partyBase = 0x01400, boxBase = 0x04E00, title = "Sun / Moon" },
  usum = { size = 0x6CC00, partyBase = 0x01600, boxBase = 0x05200, title = "Ultra Sun / Ultra Moon" },
}
local PARTY_SIZE, PARTY_STRIDE = 6, 260
local BOX_COUNT, BOX_SLOTS, RECORD_SIZE = 32, 30, 232
local BOX_BLOCK_SIZE = BOX_COUNT * BOX_SLOTS * RECORD_SIZE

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
local function p16(bytes, o, n)
  bytes[o + 1], bytes[o + 2] = n % 256, math.floor(n / 256) % 256
end
local function crc16(s, offset, length)
  local top, bot = 0xFF, 0xFF
  for i = offset + 1, offset + length do
    local x = bit.bxor(s:byte(i), top)
    x = bit.bxor(x, bit.rshift(x, 4))
    top = bit.band(bit.bxor(bot, bit.rshift(x, 3), bit.lshift(x, 4)), 0xFF)
    bot = bit.band(bit.bxor(x, bit.lshift(x, 5)), 0xFF)
  end
  return top * 256 + bot
end
local function toString(bytes)
  local chunks = {}
  for i = 1, #bytes, 4096 do
    chunks[#chunks + 1] = string.char(unpack(bytes, i, math.min(i + 4095, #bytes)))
  end
  return table.concat(chunks)
end
local function byteTable(s) return { s:byte(1, #s) } end
local function replace(bytes, offset, s)
  for i = 1, #s do bytes[offset + i] = s:byte(i) end
end
local function tableSlice(bytes, offset, length)
  local out = {}
  for i = 1, length do out[i] = string.char(bytes[offset + i]) end
  return table.concat(out)
end
local function toHex(s)
  return (s:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end
local function fromHex(s)
  if type(s) ~= "string" or #s ~= RECORD_SIZE * 2 or s:find("[^0-9a-fA-F]") then return nil end
  return (s:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function validBlock(bytes, id, offset, length)
  local infoBase = #bytes - 0x200
  local info = infoBase + 0x14 + id * 8
  return info + 8 <= #bytes and offset + length <= #bytes
    and u32(bytes, info) == length and u16(bytes, info + 4) == id
    and crc16(bytes, offset, length) == u16(bytes, info + 6)
end
local function decodeRecord(raw)
  if type(raw) ~= "string" or #raw ~= RECORD_SIZE then return nil end
  local decoded = Gen7bSave.decodeRecord(raw .. string.rep(string.char(0), 28))
  if not decoded then return nil end
  local pid = u32(raw, 24)
  local tid, sid = u16(raw, 12), u16(raw, 14)
  local experience = u32(raw, 16)
  if not pid or not tid or not sid or not experience then return nil end
  decoded.personality, decoded.otId, decoded.otSecretId = pid, tid, sid
  decoded.experience = experience
  decoded.level = Experience.level(decoded.species, experience)
  decoded.raw, decoded.encrypted = raw, raw
  return decoded
end
local function validSave(bytes, variant)
  local layout = LAYOUTS[variant]
  if type(bytes) ~= "string" or not layout or #bytes ~= layout.size then
    return nil, "This Gen 7 adapter received an unsupported save size or game profile."
  end
  local infoBase = #bytes - 0x200
  if bytes:sub(infoBase + 0x11, infoBase + 0x14) ~= "FEEB" then
    return nil, "No Gen 7 BEEF block table found; the save may be encrypted or unsupported."
  end
  if not validBlock(bytes, 4, layout.partyBase, 0x61C) then
    return nil, ("The %s party block checksum is invalid."):format(layout.title)
  end
  if not validBlock(bytes, 14, layout.boxBase, BOX_BLOCK_SIZE) then
    return nil, ("The %s storage block checksum is invalid."):format(layout.title)
  end
  return true
end

function Gen7Save.read(bytes, variant)
  local layout = LAYOUTS[variant or "sm"]
  local ok, why = validSave(bytes, variant or "sm")
  if not ok then return nil, why end
  local records, partyCount = {}, math.min(bytes:byte(layout.partyBase + PARTY_SIZE * PARTY_STRIDE + 1) or 0, PARTY_SIZE)
  for box = 0, BOX_COUNT - 1 do
    for slot = 0, BOX_SLOTS - 1 do
      local offset = layout.boxBase + (box * BOX_SLOTS + slot) * RECORD_SIZE
      local raw = bytes:sub(offset + 1, offset + RECORD_SIZE)
      local mon = decodeRecord(raw)
      if mon then
        mon.recordData, mon.recordFormat = toHex(raw), "pk7"
        mon.location = { kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1) }
        records[#records + 1] = mon
      end
    end
  end
  for slot = 0, partyCount - 1 do
    local offset = layout.partyBase + slot * PARTY_STRIDE
    local raw = bytes:sub(offset + 1, offset + RECORD_SIZE)
    local mon = decodeRecord(raw)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pk7"
      mon.location = { kind = "party", slot = slot + 1,
        label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return { generation = 7, title = layout.title, records = records, warnings = {} }
end

function Gen7Save.write(bytes, changes, variant)
  variant = variant or "sm"
  local layout = LAYOUTS[variant]
  local valid, why = Gen7Save.read(bytes, variant)
  if not valid then return nil, why end
  if type(changes) ~= "table" then return nil, "Gen 7 save changes are missing." end
  local out = byteTable(bytes)
  local partyCountOffset = layout.partyBase + PARTY_SIZE * PARTY_STRIDE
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
    if not raw then return nil, "A selected Gen 7 Pokémon has invalid record data." end
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = layout.boxBase + ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * RECORD_SIZE
      if bytes:sub(offset + 1, offset + RECORD_SIZE) ~= raw then
        return nil, ("That Pokémon changed in the %s save. Reload before moving it."):format(layout.title)
      end
      replace(out, offset, string.rep(string.char(0), RECORD_SIZE))
    elseif loc.kind == "party" and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = layout.partyBase + (loc.slot - 1) * PARTY_STRIDE
      if bytes:sub(offset + 1, offset + RECORD_SIZE) ~= raw then
        return nil, ("That party Pokémon changed in the %s save. Reload before moving it."):format(layout.title)
      end
      for slot = loc.slot - 1, partyCount - 2 do
        local sourceOffset = layout.partyBase + (slot + 1) * PARTY_STRIDE
        local targetOffset = layout.partyBase + slot * PARTY_STRIDE
        replace(out, targetOffset, tableSlice(out, sourceOffset, PARTY_STRIDE))
      end
      replace(out, layout.partyBase + (partyCount - 1) * PARTY_STRIDE,
        string.rep(string.char(0), PARTY_STRIDE))
      partyCount = partyCount - 1
      out[partyCountOffset + 1] = partyCount
    else
      return nil, ("Choose a valid %s PC or party location."):format(layout.title)
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not decodeRecord(raw) then
      return nil, ("Only valid Gen 7 Pokémon records can be moved into %s."):format(layout.title)
    end
    local loc = item.location or {}
    if loc.kind == "party" then
      return nil, ("Move Pokémon into a %s PC box; party placement is not supported yet."):format(layout.title)
    end
    local target = type(loc.box) == "number" and loc.box or nil
    if target and (target < 1 or target > BOX_COUNT) then
      return nil, ("Choose a valid %s box."):format(layout.title)
    end
    local first = target and (target - 1) * BOX_SLOTS or 0
    local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
    local free
    for slot = first, last do
      local offset = layout.boxBase + slot * RECORD_SIZE
      if not decodeRecord(tableSlice(out, offset, RECORD_SIZE)) then free = offset; break end
    end
    if not free then return nil, target and "The selected box is full." or "Gen 7 storage is full." end
    replace(out, free, raw)
  end
  local outString = toString(out)
  local infoBase = #bytes - 0x200
  p16(out, infoBase + 0x14 + 4 * 8 + 6, crc16(outString, layout.partyBase, 0x61C))
  p16(out, infoBase + 0x14 + 14 * 8 + 6, crc16(outString, layout.boxBase, BOX_BLOCK_SIZE))
  outString = toString(out)
  local checked, checkWhy = Gen7Save.read(outString, variant)
  if not checked then return nil, "The staged Gen 7 save failed verification: " .. tostring(checkWhy) end
  return outString
end

function Gen7Save.adapter(id, title, variant)
  return {
    id = id, title = title,
    identify = function(bytes) return Gen7Save.read(bytes, variant) and 1 or false end,
    read = function(bytes) return Gen7Save.read(bytes, variant) end,
    write = function(bytes, changes) return Gen7Save.write(bytes, changes, variant) end,
  }
end

return Gen7Save
