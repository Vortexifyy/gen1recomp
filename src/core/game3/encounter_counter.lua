-- Shiny-hunt encounter counter stored independently from cartridge saves.
-- Every change is written immediately so closing without an in-game save is safe.

local Counter = {}
local memory = {}

local function path(session)
  local version = type(session) == "table" and tostring(session.version or "default") or "default"
  version = version:lower():gsub("[^%w_-]", "_")
  return "encounter-counter-" .. version .. ".txt"
end

local function read(session)
  local key = path(session)
  if memory[key] then return memory[key] end
  local data
  if love and love.filesystem and love.filesystem.read then
    local ok, value = pcall(love.filesystem.read, key)
    if ok then data = value end
  end
  local count, enabled = 0, true
  if type(data) == "string" then
    local a, b = data:match("^(%-?%d+)%s*\n?([01]?)")
    count = math.max(0, math.floor(tonumber(a) or 0))
    enabled = b ~= "0"
  end
  memory[key] = { count = count, enabled = enabled }
  return memory[key]
end

local function write(session, state)
  memory[path(session)] = state
  if love and love.filesystem and love.filesystem.write then
    local ok, err = pcall(love.filesystem.write, path(session),
      tostring(state.count) .. "\n" .. (state.enabled and "1" or "0"))
    if not ok then
      print("[encounter-counter] save failed: " .. tostring(err))
    end
  end
  return state
end

function Counter.get(session)
  local state = read(session)
  return state.count, state.enabled
end

function Counter.setEnabled(session, enabled)
  local state = read(session)
  state.enabled = enabled == true
  write(session, state)
end

function Counter.setCount(session, count)
  local state = read(session)
  state.count = math.max(0, math.floor(tonumber(count) or 0))
  write(session, state)
end

function Counter.increment(session)
  local state = read(session)
  if state.enabled then
    state.count = state.count + 1
    write(session, state)
  end
  return state.count
end

return Counter
