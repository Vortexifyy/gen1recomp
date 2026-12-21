-- ExternalHome -- generation-neutral Home storage for records imported from
-- external save adapters. Source saves are read-only: this module copies records.
local Serializer = require("src.core.SaveSerializer")
local TransferRecord = require("src.save_convert.TransferRecord")

local Home = { PATH = "box/external-home.lua", FORMAT = 1, BOXES = 25, SLOTS = 60 }

local function whole(value, lo, hi)
  return type(value) == "number" and value == math.floor(value) and value >= lo and value <= hi
end

function Home.new()
  return { format = Home.FORMAT, revision = 0, nextId = 1, boxes = {} }
end

function Home.validate(state)
  if type(state) ~= "table" or state.format ~= Home.FORMAT
      or not whole(state.revision, 0, 2 ^ 53 - 1)
      or not whole(state.nextId, 1, 2 ^ 53 - 1) or type(state.boxes) ~= "table" then
    return nil, "Home storage format is invalid."
  end
  local ids = {}
  for box = 1, Home.BOXES do
    local slots = state.boxes[box]
    if slots == nil then slots = {} end
    if type(slots) ~= "table" then return nil, "A Home box is invalid." end
    for slot, entry in pairs(slots) do
      if not whole(slot, 1, Home.SLOTS) or type(entry) ~= "table"
          or not whole(entry.id, 1, state.nextId - 1) or ids[entry.id] then
        return nil, "A Home slot is invalid."
      end
      local record, why = TransferRecord.validate(entry.record)
      if not record then return nil, why end
      ids[entry.id] = true
    end
  end
  for box in pairs(state.boxes) do
    if not whole(box, 1, Home.BOXES) then return nil, "A Home box index is invalid." end
  end
  return state
end

function Home.free(state, box)
  if not whole(box, 1, Home.BOXES) then return nil end
  local slots = state.boxes[box] or {}
  for slot = 1, Home.SLOTS do if slots[slot] == nil then return slot end end
  return nil
end

function Home.deposit(state, record, box)
  local valid, why = Home.validate(state)
  if not valid then return nil, why end
  if not whole(box, 1, Home.BOXES) then return nil, "Choose a valid Home box." end
  local safe, recordWhy = TransferRecord.validate(record)
  if not safe then return nil, recordWhy end
  local function sameOrigin(existing, incoming)
    local a, b = existing and existing.origin, incoming and incoming.origin
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    local x, y = a.location or {}, b.location or {}
    return a.savePath == b.savePath and x.kind == y.kind and x.box == y.box and x.slot == y.slot
      and existing.recordData == incoming.recordData and existing.recordFormat == incoming.recordFormat
  end
  for b = 1, Home.BOXES do
    for s, entry in pairs(state.boxes[b] or {}) do
      if sameOrigin(entry.record, safe) then
        return state, { id = entry.id, box = b, slot = s, existing = true }
      end
    end
  end
  local slot = Home.free(state, box)
  if not slot then return nil, "That Home box is full." end
  local nextState = {
    format = state.format, revision = state.revision + 1,
    nextId = state.nextId + 1, boxes = {},
  }
  for b, slots in pairs(state.boxes) do
    local copy = {}
    for s, entry in pairs(slots) do copy[s] = entry end
    nextState.boxes[b] = copy
  end
  nextState.boxes[box] = nextState.boxes[box] or {}
  nextState.boxes[box][slot] = { id = state.nextId, record = safe }
  return nextState, { id = state.nextId, box = box, slot = slot }
end

function Home.remove(state, box, slot)
  local valid, why = Home.validate(state)
  if not valid then return nil, why end
  if not whole(box, 1, Home.BOXES) or not whole(slot, 1, Home.SLOTS)
      or not state.boxes[box] or not state.boxes[box][slot] then
    return nil, "That Home Pokémon is not in the selected slot."
  end
  local nextState = { format = state.format, revision = state.revision + 1,
    nextId = state.nextId, boxes = {} }
  for b, slots in pairs(state.boxes) do
    local copy = {}
    for s, entry in pairs(slots) do if b ~= box or s ~= slot then copy[s] = entry end end
    nextState.boxes[b] = copy
  end
  return nextState
end

function Home.move(state, fromBox, fromSlot, toBox, toSlot)
  local valid, why = Home.validate(state)
  if not valid then return nil, why end
  if not whole(fromBox, 1, Home.BOXES) or not whole(fromSlot, 1, Home.SLOTS)
      or not whole(toBox, 1, Home.BOXES) or not whole(toSlot, 1, Home.SLOTS) then
    return nil, "Choose valid Home slots."
  end
  local source = state.boxes[fromBox] and state.boxes[fromBox][fromSlot]
  if not source then return nil, "The source Home slot is empty." end
  if state.boxes[toBox] and state.boxes[toBox][toSlot] then return nil, "The destination Home slot is full." end
  local nextState = Home.remove(state, fromBox, fromSlot)
  nextState.revision = state.revision + 1
  nextState.boxes[toBox] = nextState.boxes[toBox] or {}
  nextState.boxes[toBox][toSlot] = source
  return nextState
end

function Home.list(state)
  local out = {}
  for box = 1, Home.BOXES do
    for slot = 1, Home.SLOTS do
      local entry = state.boxes[box] and state.boxes[box][slot]
      if entry then out[#out + 1] = { id = entry.id, box = box, slot = slot, record = entry.record } end
    end
  end
  return out
end

function Home.count(state)
  local count = 0
  for _, slots in pairs(state.boxes or {}) do
    for _ in pairs(slots) do count = count + 1 end
  end
  return count
end

function Home.load(fs)
  local body = fs.read(Home.PATH)
  if not body then
    if fs.getInfo(Home.PATH) then return nil, "Home storage could not be read." end
    return Home.new()
  end
  local state, err = Serializer.decode(body)
  if not state then return nil, "Home storage could not be decoded: " .. tostring(err) end
  return Home.validate(state)
end

function Home.save(fs, state)
  local valid, why = Home.validate(state)
  if not valid then return nil, why end
  local body = Serializer.encode(valid)
  local ok = fs.write(Home.PATH, body)
  if not ok or fs.read(Home.PATH) ~= body then
    return nil, "Home storage could not be saved and verified."
  end
  return body
end

return Home
