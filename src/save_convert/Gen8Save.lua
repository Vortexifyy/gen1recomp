-- Read/write support for raw Pokémon Sword and Shield main saves.
-- Rewrites are staged and hash-verified before replacing the source file.
local bit = require("bit")
local Gen8Save = {}
local Experience = require("src.save_convert.Experience")
local SIZE = 0x18764A
local BOX_KEY, PARTY_KEY = 0x0D66012C, 0x2985FE5D
local BOX_COUNT, BOX_SLOTS, SLOT_SIZE = 32, 30, 0x158
local STORED_SIZE = 0x148

local function fromHex(s)
  return (s:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end
local INTRO = fromHex("9EC99CD70ED33C44FB9303DCEB39B42A1947E9634BA2334416BF82A2BA6355B63D9DF24B5F7B6AB2621DC21B68E5C8B53A059000E8A8103DE2ECF00CB2ED4F6D")
local OUTRO = fromHex("D6C01C598BC8B8CB46E153FC828C757513E045DF32693C75F059F8D9A25FB217E08052DBEA8973997579AFCB2E8007E6F126E0030AE66FF641BF7E59C2AE55FD")
local PAD = fromHex("A092D10607DB32A1AE01F5C51E844FE353CA37F4A7B04DA018B7C297DA5F532B75FA4816F8D48A6F6105F4E2FD04B5A30FFC4492CB32E61BB9B12E01B0565336D2D1503DDE5B2E0E52FDDF2F7BCA6350A4675D2317C052E1A6307C2BB670365B2A276933F5637B363F269BA3ED7A5300A448B3509E14A052DE7E102B1B776E00")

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
local function p16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function p32(n)
  if n < 0 then n = n + 4294967296 end
  return string.char(n % 256, math.floor(n / 256) % 256,
    math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end
local function unsigned(n) return n < 0 and n + 4294967296 or n end
local function xorshift(seed)
  local state = bit.tobit(seed)
  local v = seed
  local pop = 0
  while v > 0 do pop = pop + v % 2; v = math.floor(v / 2) end
  for _ = 1, pop do
    state = bit.bxor(state, bit.lshift(state, 2))
    state = bit.bxor(state, bit.rshift(state, 15))
    state = bit.bxor(state, bit.lshift(state, 13))
  end
  local counter = 0
  return function()
    local value = bit.band(bit.rshift(state, counter * 8), 0xFF)
    if counter == 3 then
      state = bit.bxor(state, bit.lshift(state, 2))
      state = bit.bxor(state, bit.rshift(state, 15))
      state = bit.bxor(state, bit.lshift(state, 13))
      counter = 0
    else counter = counter + 1 end
    return value
  end
end
local function xorString(s, nextByte)
  local out = {}
  for i = 1, #s do out[i] = string.char(bit.bxor(s:byte(i), nextByte())) end
  return table.concat(out)
end
local function cryptOuter(payload)
  local out = {}
  for i = 1, #payload do out[i] = string.char(bit.bxor(payload:byte(i), PAD:byte(((i - 1) % 127) + 1))) end
  return table.concat(out)
end
local function hash(data)
  if not love or not love.data or not love.data.hash then
    return nil, "SHA-256 support is unavailable in this G1R build."
  end
  local ok, result = pcall(love.data.hash, "sha256", INTRO .. data .. OUTRO)
  if not ok or type(result) ~= "string" then return nil, "Could not calculate the Sword save hash." end
  return result
end
local function verifyHash(bytes)
  if type(bytes) ~= "string" or #bytes ~= SIZE then return nil, "Expected a raw Sword / Shield main save." end
  local digest, why = hash(bytes:sub(1, -33))
  if not digest then return nil, why end
  if digest ~= bytes:sub(-32) then return nil, "Sword / Shield save hash is invalid." end
  return true
end

local TYPE_SIZE = {[3]=1,[8]=1,[9]=2,[10]=4,[11]=8,[12]=1,[13]=2,[14]=4,[15]=8,[16]=4,[17]=8}
local function readBlocks(payload)
  local blocks, offset = {_order = {}}, 1
  while offset <= #payload do
    if offset + 4 > #payload then return nil, "Sword save block table is truncated." end
    local key = u32(payload, offset - 1); offset = offset + 4
    local nextByte = xorshift(key)
    local kind = bit.bxor(payload:byte(offset), nextByte()); offset = offset + 1
    local sub, size, data
    if kind == 1 or kind == 2 or kind == 3 then
      data = ""
    elseif kind == 4 or kind == 5 then
      if offset + 3 > #payload then return nil, "Sword save block header is truncated." end
      size = unsigned(bit.bxor(u32(payload, offset - 1), nextByte()+nextByte()*256+nextByte()*65536+nextByte()*16777216))
      offset = offset + 4
      if kind == 5 then
        sub = bit.bxor(payload:byte(offset), nextByte()); offset = offset + 1
        local unit = TYPE_SIZE[sub]
        if not unit then return nil, "Sword save has an unsupported array type." end
        size = size * unit
      end
      if size < 0 or offset + size - 1 > #payload then return nil, "Sword save block length is invalid." end
      data = xorString(payload:sub(offset, offset + size - 1), nextByte)
      offset = offset + size
    else
      size = TYPE_SIZE[kind]
      if not size or offset + size - 1 > #payload then return nil, "Sword save has an unsupported block type." end
      data = xorString(payload:sub(offset, offset + size - 1), nextByte)
      offset = offset + size
    end
    if blocks[key] then return nil, "Sword save contains a duplicate block key." end
    blocks[key] = {key=key, kind=kind, sub=sub, data=data}
    blocks._order[#blocks._order+1] = key
  end
  return blocks
end
local function decrypt(bytes)
  local ok, why = verifyHash(bytes)
  if not ok then return nil, why end
  local payload = cryptOuter(bytes:sub(1, -33))
  return readBlocks(payload)
end
local function serializeBlock(block)
  local key, kind, data = block.key, block.kind, block.data
  local nextByte = xorshift(key)
  local out = {p32(key), string.char(bit.bxor(kind, nextByte()))}
  if kind == 4 then
    out[#out+1] = p32(unsigned(bit.bxor(#data, nextByte()+nextByte()*256+nextByte()*65536+nextByte()*16777216)))
  elseif kind == 5 then
    local unit = TYPE_SIZE[block.sub]
    if not unit then return nil, "Unsupported Sword array type." end
    out[#out+1] = p32(unsigned(bit.bxor(#data / unit, nextByte()+nextByte()*256+nextByte()*65536+nextByte()*16777216)))
    out[#out+1] = string.char(bit.bxor(block.sub, nextByte()))
  elseif kind ~= 1 and kind ~= 2 and kind ~= 3 and not TYPE_SIZE[kind] then
    return nil, "Unsupported Sword block type."
  end
  if #data > 0 then out[#out+1] = xorString(data, nextByte) end
  return table.concat(out)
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
local function encodeUTF8(code)
  if code < 0x80 then return string.char(code) end
  if code < 0x800 then return string.char(0xC0+math.floor(code/64),0x80+code%64) end
  return string.char(0xE0+math.floor(code/4096),0x80+math.floor(code/64)%64,0x80+code%64)
end
local function decodeNickname(bytes)
  local out, i = {}, 0x59
  while i + 1 <= 0x72 do
    local code = bytes[i] + bytes[i+1]*256
    if code == 0 then break end
    if code >= 0xD800 and code <= 0xDFFF then
      out[#out+1] = "?"
    else out[#out+1] = encodeUTF8(code) end
    i = i + 2
  end
  return table.concat(out)
end
local function decodeRecord(raw)
  if #raw ~= SLOT_SIZE then return nil end
  local ec = u32(raw, 0)
  local bytes = {raw:byte(1, #raw)}
  local seed = ec
  for offset = 8, STORED_SIZE - 1, 2 do
    seed = nextSeed(seed)
    local value = bit.bxor(bytes[offset+1] + bytes[offset+2]*256, math.floor(seed/65536))
    bytes[offset+1], bytes[offset+2] = value%256, math.floor(value/256)%256
  end
  seed = ec
  for offset = STORED_SIZE, SLOT_SIZE - 1, 2 do
    seed = nextSeed(seed)
    local value = bit.bxor(bytes[offset+1] + bytes[offset+2]*256, math.floor(seed/65536))
    bytes[offset+1], bytes[offset+2] = value%256, math.floor(value/256)%256
  end
  local order = ORDERS[(math.floor(ec/8192)%32)%24+1]
  local current = {0,1,2,3}
  for slot = 1, 3 do
    local desired, found = order[slot], slot
    while current[found] ~= desired do found = found + 1 end
    if found ~= slot then
      local a, b = 9+(slot-1)*80, 9+(found-1)*80
      for j=0,79 do bytes[a+j],bytes[b+j]=bytes[b+j],bytes[a+j] end
      current[slot],current[found]=current[found],current[slot]
    end
  end
  local sum = 0
  for o=8,STORED_SIZE-2,2 do sum=(sum+bytes[o+1]+bytes[o+2]*256)%65536 end
  local checksum=bytes[7]+bytes[8]*256
  local species=bytes[9]+bytes[10]*256
  if checksum ~= sum or species < 1 or species > 1025 then return nil end
  local tid=bytes[13]+bytes[14]*256
  local sid=bytes[15]+bytes[16]*256
  local pid=bytes[0x1D]+bytes[0x1E]*256+bytes[0x1F]*65536+bytes[0x20]*16777216
  local experience = bytes[0x11] + bytes[0x12] * 256
    + bytes[0x13] * 65536 + bytes[0x14] * 16777216
  local level = Experience.level(species, experience)
  local shiny = unsigned(bit.bxor(tid,sid,bit.band(pid,0xFFFF),bit.rshift(pid,16))) < 16
  return {species=species, experience=experience, shiny=shiny, isShiny=shiny,
    level=level, nickname=decodeNickname(bytes)}
end
local function fromHex(s)
  if type(s) ~= "string" or #s ~= SLOT_SIZE*2 or s:find("[^0-9a-fA-F]") then return nil end
  return (s:gsub("%x%x", function(p) return string.char(tonumber(p,16)) end))
end
local function toHex(s)
  return (s:gsub(".", function(ch) return ("%02x"):format(ch:byte()) end))
end
local function replace(s, offset, data)
  return s:sub(1, offset-1) .. data .. s:sub(offset+#data)
end
local EMPTY = string.rep("\0", SLOT_SIZE)
local function emptySlot(raw)
  if raw == EMPTY then return true end
  return u32(raw,0)==0 and u16(raw,4)==0 and u16(raw,6)==0x0120
end
local function recordRows(blocks)
  local box, party = blocks[BOX_KEY], blocks[PARTY_KEY]
  if not box or #box.data ~= BOX_COUNT*BOX_SLOTS*SLOT_SIZE then return nil, "Sword box data is missing or unsupported." end
  if not party or #party.data ~= 6*SLOT_SIZE+4 then return nil, "Sword party data is missing or unsupported." end
  local records = {}
  for i=0,BOX_COUNT*BOX_SLOTS-1 do
    local raw=box.data:sub(i*SLOT_SIZE+1,(i+1)*SLOT_SIZE)
    local mon=decodeRecord(raw)
    if mon then
      mon.recordData, mon.recordFormat = toHex(raw), "pk8"
      mon.location={kind="box",box=math.floor(i/BOX_SLOTS)+1,slot=i%BOX_SLOTS+1,
        label=("Box %d, slot %d"):format(math.floor(i/BOX_SLOTS)+1,i%BOX_SLOTS+1)}
      records[#records+1]=mon
    end
  end
  local count=math.min(party.data:byte(6*SLOT_SIZE+1) or 0,6)
  for i=0,count-1 do
    local raw=party.data:sub(i*SLOT_SIZE+1,(i+1)*SLOT_SIZE)
    local mon=decodeRecord(raw)
    if mon then
      mon.recordData,mon.recordFormat=toHex(raw),"pk8"
      mon.location={kind="party",slot=i+1,label=("Party slot %d"):format(i+1)}
      records[#records+1]=mon
    end
  end
  return records
end

function Gen8Save.read(bytes)
  local blocks, why=decrypt(bytes)
  if not blocks then return nil, why end
  local records
  records,why=recordRows(blocks)
  if not records then return nil, why end
  return {generation=8,title="Sword / Shield",records=records,readOnly=false}
end

Gen8Save.decodeRecord = decodeRecord

function Gen8Save.write(bytes, changes)
  local blocks, why=decrypt(bytes)
  if not blocks then return nil, why end
  if type(changes)~="table" then return nil,"Sword save changes are missing." end
  local box,party=blocks[BOX_KEY],blocks[PARTY_KEY]
  if not box or not party then return nil,"Sword storage blocks are missing." end
  local blank=EMPTY
  for i=0,BOX_COUNT*BOX_SLOTS-1 do
    local raw=box.data:sub(i*SLOT_SIZE+1,(i+1)*SLOT_SIZE)
    if emptySlot(raw) then blank=raw;break end
  end
  local changedBox, changedParty=box.data,party.data
  local count=math.min(changedParty:byte(6*SLOT_SIZE+1) or 0,6)
  local removals={}
  for _,item in ipairs(changes.remove or {}) do removals[#removals+1]=item end
  table.sort(removals,function(a,b)
    local la,lb=a.location or a,b.location or b
    if la.kind=="party" and lb.kind=="party" then return (la.slot or 0)>(lb.slot or 0) end
    return la.kind=="party" and lb.kind~="party"
  end)
  for _,item in ipairs(removals) do
    local loc=item.location or item
    local raw=fromHex(item.recordData or item.record_data or "")
    if not raw then return nil,"A selected Sword Pokémon has invalid record data." end
    local index
    if loc.kind=="box" and type(loc.box)=="number" and type(loc.slot)=="number"
        and loc.box>=1 and loc.box<=BOX_COUNT and loc.slot>=1 and loc.slot<=BOX_SLOTS then
      index=(loc.box-1)*BOX_SLOTS+loc.slot-1
      local present=changedBox:sub(index*SLOT_SIZE+1,(index+1)*SLOT_SIZE)
      if present~=raw then return nil,"That Pokémon changed in Sword. Reload its save before moving it." end
      changedBox=replace(changedBox,index*SLOT_SIZE+1,blank)
    elseif loc.kind=="party" and type(loc.slot)=="number" and loc.slot>=1 and loc.slot<=count then
      index=loc.slot-1
      local present=changedParty:sub(index*SLOT_SIZE+1,(index+1)*SLOT_SIZE)
      if present~=raw then return nil,"That party Pokémon changed in Sword. Reload before moving it." end
      local chunks={}
      for i=0,count-1 do
        if i~=index then chunks[#chunks+1]=changedParty:sub(i*SLOT_SIZE+1,(i+1)*SLOT_SIZE) end
      end
      chunks[#chunks+1]=blank
      changedParty=table.concat(chunks)..string.char(count-1)..changedParty:sub(6*SLOT_SIZE+2)
      count=count-1
    else return nil,"Choose a valid Sword PC or party location." end
  end
  for _,item in ipairs(changes.insert or {}) do
    local raw=fromHex(item.recordData or item.record_data or "")
    if not raw or not decodeRecord(raw) then return nil,"Only valid PK8 Pokémon can be moved into Sword / Shield." end
    local loc=item.location or {}
    if loc.kind=="party" then
      if count>=6 then return nil,"The Sword party is full." end
      changedParty=replace(changedParty,count*SLOT_SIZE+1,raw)
      count=count+1
      changedParty=replace(changedParty,6*SLOT_SIZE+1,string.char(count))
    else
      local target=type(loc.box)=="number" and loc.box or nil
      local found
      local first=target and (target-1)*BOX_SLOTS or 0
      local last=target and first+BOX_SLOTS-1 or BOX_COUNT*BOX_SLOTS-1
      if target and (target<1 or target>BOX_COUNT) then return nil,"Choose a valid Sword box." end
      for i=first,last do
        local present=changedBox:sub(i*SLOT_SIZE+1,(i+1)*SLOT_SIZE)
        if emptySlot(present) then found=i;break end
      end
      if not found then return nil,target and "The selected Sword box is full." or "Sword storage is full." end
      changedBox=replace(changedBox,found*SLOT_SIZE+1,raw)
    end
  end
  box.data,party.data=changedBox,changedParty
  local serialized={}
  for _,key in ipairs(blocks._order or {}) do
    local part, err=serializeBlock(blocks[key])
    if not part then return nil,err end
    serialized[#serialized+1]=part
  end
  local plain=table.concat(serialized)..string.rep("\0",32)
  local encrypted=cryptOuter(plain:sub(1,-33))
  local digest, hashWhy=hash(encrypted)
  if not digest then return nil,hashWhy end
  return encrypted..digest
end

function Gen8Save.writeFile(path, changes)
  local SaveData=require("src.core.SaveData")
  local function readFile(p)
    local f,e=SaveData.openNative(p,"rb");if not f then return nil,e end
    local data=f:read("*a");f:close();return data
  end
  local function writeFile(p,data)
    local f,e=SaveData.openNative(p,"wb");if not f then return nil,e end
    local ok,err=f:write(data);if f.flush then f:flush() end;f:close()
    if ok==nil then return nil,err end
    return true
  end
  local original,err=readFile(path);if not original then return nil,"Could not read Sword save: "..tostring(err) end
  local output,why=Gen8Save.write(original,changes);if not output then return nil,why end
  local check=Gen8Save.read(output);if not check then return nil,"The staged Sword save failed verification." end
  local backup,temp=path..".g1r.bak",path..".g1r.tmp"
  local ok
  ok,err=writeFile(backup,original);if not ok then return nil,"Could not keep a backup of the Sword save: "..tostring(err) end
  ok,err=writeFile(temp,output);if not ok then return nil,"Could not stage the updated Sword save: "..tostring(err) end
  local staged=readFile(temp)
  if staged~=output or not Gen8Save.read(staged) then return nil,"The staged Sword save did not verify; original is untouched." end
  ok,err=writeFile(path,output)
  if not ok or readFile(path)~=output or not Gen8Save.read(output) then
    writeFile(path,original)
    return nil,"Could not verify the updated Sword save; the original was restored."
  end
  pcall(SaveData.removeNative,temp)
  return true,check,backup
end

function Gen8Save.decodeContainer(bytes)
  if type(bytes) ~= "string" or #bytes < 33 then return nil, "The save container is truncated." end
  local digest, why = hash(bytes:sub(1, -33))
  if not digest then return nil, why end
  if digest ~= bytes:sub(-32) then return nil, "The save container hash is invalid." end
  return readBlocks(cryptOuter(bytes:sub(1, -33)))
end

function Gen8Save.encodeContainer(blocks)
  if type(blocks) ~= "table" or type(blocks._order) ~= "table" then
    return nil, "The save block list is invalid."
  end
  local serialized = {}
  for _, key in ipairs(blocks._order) do
    local part, why = serializeBlock(blocks[key])
    if not part then return nil, why end
    serialized[#serialized + 1] = part
  end
  local plain = table.concat(serialized) .. string.rep(string.char(0), 32)
  local encrypted = cryptOuter(plain:sub(1, -33))
  local digest, why = hash(encrypted)
  if not digest then return nil, why end
  return encrypted .. digest
end

return Gen8Save
