-- Read and backed-up writer for decrypted Pokémon Brilliant Diamond /
-- Shining Pearl main saves. Revision-specific file lengths are accepted,
-- while the fixed save hash and party/box boundaries are verified.
local Gen8Save = require("src.save_convert.Gen8Save")
local Gen8BDSP = {}

local SIZES = { [0xE9828]=true, [0xEDC20]=true, [0xEED8C]=true, [0xEF0A4]=true }
local SLOT_SIZE, BOX_BASE, BOX_COUNT, BOX_SLOTS = 0x158, 0x14EF4, 40, 30
local PARTY_BASE, HASH_OFFSET, HASH_SIZE = 0, 0xE9818, 16
local ZERO_SLOT = string.rep(string.char(0), SLOT_SIZE)

local function fromHex(s)
  if type(s) ~= "string" or #s ~= SLOT_SIZE * 2 or s:find("[^0-9a-fA-F]") then return nil end
  return (s:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end
local function toHex(s)
  return (s:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end
local function replace(s, offset, value)
  return s:sub(1, offset) .. value .. s:sub(offset + #value + 1)
end
local function hash(bytes)
  if not (love and love.data and love.data.hash) then
    return nil, "MD5 support is unavailable in this G1R build."
  end
  local zeroed = replace(bytes, HASH_OFFSET, string.rep(string.char(0), HASH_SIZE))
  local ok, digest = pcall(love.data.hash, "md5", zeroed)
  if not ok or type(digest) ~= "string" or #digest ~= HASH_SIZE then
    return nil, "Could not calculate the BDSP save hash."
  end
  return digest
end
local function validate(bytes)
  if type(bytes) ~= "string" or not SIZES[#bytes] then
    return nil, "Expected a decrypted Brilliant Diamond / Shining Pearl save export."
  end
  if #bytes < BOX_BASE + BOX_COUNT * BOX_SLOTS * SLOT_SIZE or #bytes < HASH_OFFSET + HASH_SIZE then
    return nil, "The BDSP save is truncated."
  end
  local digest, why = hash(bytes)
  if not digest then return nil, why end
  if bytes:sub(HASH_OFFSET + 1, HASH_OFFSET + HASH_SIZE) ~= digest then
    return nil, "The BDSP save hash is invalid."
  end
  return true
end
local function decode(raw)
  local mon = Gen8Save.decodeRecord(raw)
  if mon then mon.isShiny = mon.shiny end
  return mon
end

function Gen8BDSP.read(bytes)
  local ok, why = validate(bytes)
  if not ok then return nil, why end
  local records = {}
  for box = 0, BOX_COUNT - 1 do
    for slot = 0, BOX_SLOTS - 1 do
      local offset = BOX_BASE + (box * BOX_SLOTS + slot) * SLOT_SIZE
      local raw = bytes:sub(offset + 1, offset + SLOT_SIZE)
      local mon = decode(raw)
      if mon then
        mon.recordData, mon.recordFormat = toHex(raw), "pb8"
        mon.location = { kind = "box", box = box + 1, slot = slot + 1,
          label = ("Box %d, slot %d"):format(box + 1, slot + 1) }
        records[#records + 1] = mon
      end
    end
  end
  local partyCountOffset = PARTY_BASE + 6 * SLOT_SIZE
  local count = math.min(bytes:byte(partyCountOffset + 1) or 0, 6)
  for slot = 0, count - 1 do
    local offset = PARTY_BASE + slot * SLOT_SIZE
    local raw = bytes:sub(offset + 1, offset + SLOT_SIZE)
    local mon = decode(raw)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pb8"
      mon.location = { kind = "party", slot = slot + 1,
        label = ("Party slot %d"):format(slot + 1) }
      records[#records + 1] = mon
    end
  end
  return { generation = 8, title = "Brilliant Diamond / Shining Pearl", records = records, warnings = {} }
end

function Gen8BDSP.write(bytes, changes)
  local valid, why = validate(bytes)
  if not valid then return nil, why end
  if type(changes) ~= "table" then return nil, "BDSP save changes are missing." end
  local out = bytes
  local partyCountOffset = PARTY_BASE + 6 * SLOT_SIZE
  local partyCount = math.min(bytes:byte(partyCountOffset + 1) or 0, 6)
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
    if not raw then return nil, "A selected BDSP Pokémon has invalid record data." end
    if loc.kind == "box" and type(loc.box) == "number" and type(loc.slot) == "number"
        and loc.box >= 1 and loc.box <= BOX_COUNT and loc.slot >= 1 and loc.slot <= BOX_SLOTS then
      local offset = BOX_BASE + ((loc.box - 1) * BOX_SLOTS + loc.slot - 1) * SLOT_SIZE
      if bytes:sub(offset + 1, offset + SLOT_SIZE) ~= raw then
        return nil, "That Pokémon changed in the BDSP save. Reload before moving it."
      end
      out = replace(out, offset, ZERO_SLOT)
    elseif loc.kind == "party" and type(loc.slot) == "number"
        and loc.slot >= 1 and loc.slot <= partyCount then
      local offset = PARTY_BASE + (loc.slot - 1) * SLOT_SIZE
      if bytes:sub(offset + 1, offset + SLOT_SIZE) ~= raw then
        return nil, "That party Pokémon changed in the BDSP save. Reload before moving it."
      end
      for slot = loc.slot - 1, partyCount - 2 do
        local sourceOffset = PARTY_BASE + (slot + 1) * SLOT_SIZE
        local targetOffset = PARTY_BASE + slot * SLOT_SIZE
        out = replace(out, targetOffset, out:sub(sourceOffset + 1, sourceOffset + SLOT_SIZE))
      end
      out = replace(out, PARTY_BASE + (partyCount - 1) * SLOT_SIZE, ZERO_SLOT)
      partyCount = partyCount - 1
      out = replace(out, partyCountOffset, string.char(partyCount))
    else
      return nil, "Choose a valid BDSP PC or party location."
    end
  end
  for _, item in ipairs(changes.insert or {}) do
    local raw = fromHex(item.recordData or item.record_data or "")
    if not raw or not decode(raw) then
      return nil, "Only valid Gen 8 Pokémon records can be moved into BDSP."
    end
    local loc = item.location or {}
    if loc.kind == "party" then return nil, "Move Pokémon into a BDSP PC box; party placement is not supported yet." end
    local target = type(loc.box) == "number" and loc.box or nil
    if target and (target < 1 or target > BOX_COUNT) then return nil, "Choose a valid BDSP box." end
    local first = target and (target - 1) * BOX_SLOTS or 0
    local last = target and first + BOX_SLOTS - 1 or BOX_COUNT * BOX_SLOTS - 1
    local free
    for slot = first, last do
      local offset = BOX_BASE + slot * SLOT_SIZE
      if not decode(out:sub(offset + 1, offset + SLOT_SIZE)) then free = offset; break end
    end
    if not free then return nil, target and "The selected BDSP box is full." or "BDSP storage is full." end
    out = replace(out, free, raw)
  end
  local digest, hashWhy = hash(out)
  if not digest then return nil, hashWhy end
  out = replace(out, HASH_OFFSET, digest)
  local checked, checkWhy = Gen8BDSP.read(out)
  if not checked then return nil, "The staged BDSP save failed verification: " .. tostring(checkWhy) end
  return out
end

function Gen8BDSP.adapter(id, title)
  return {
    id = id, title = title,
    identify = function(bytes) return Gen8BDSP.read(bytes) and 1 or false end,
    read = Gen8BDSP.read,
    write = Gen8BDSP.write,
  }
end

return Gen8BDSP
