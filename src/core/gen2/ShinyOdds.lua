-- Configurable shiny odds for Gold, Silver, and Crystal.
--
-- Gen 2 shininess is encoded in the Pokémon's DVs. The native shiny pattern
-- is Speed/Defense/Special = 10 and Attack in {2,3,6,7,10,11,14,15}; those
-- same DVs drive the game's shiny palette, sparkle animation, gender, HP DV,
-- and Unown form. Change the DVs at generation time rather than merely
-- stamping a visual flag, so caught Pokémon remain genuinely shiny in saves.
local ShinyOdds = {}

ShinyOdds.RATES = { 1, 8, 512, 8192 }
local rate = 512
local ATTACK_DVS = { 2, 3, 6, 7, 10, 11, 14, 15 }

function ShinyOdds.normalize(value)
  value = tonumber(value)
  for _, allowed in ipairs(ShinyOdds.RATES) do
    if value == allowed then return allowed end
  end
  return 512
end

function ShinyOdds.setRate(value)
  rate = ShinyOdds.normalize(value)
  return rate
end

function ShinyOdds.getRate()
  return rate
end

local function randomInt(random, low, high)
  if random then return random(low, high) end
  if love and love.math and love.math.random then
    return love.math.random(low, high)
  end
  return math.random(low, high)
end

local function isShiny(dvs)
  if type(dvs) ~= "table" then return false end
  local attack = dvs.attack or 0
  return dvs.speed == 10 and dvs.defense == 10 and dvs.special == 10
    and (attack % 4 == 2 or attack % 4 == 3)
end

-- reroll must return a fresh ordinary DV table and may accept the injected
-- random function. Returns final DVs, shiny status, and the 1..rate roll.
function ShinyOdds.apply(dvs, reroll, random)
  local roll = randomInt(random, 1, rate)
  if roll == 1 then
    dvs.attack = ATTACK_DVS[randomInt(random, 1, #ATTACK_DVS)]
    dvs.defense, dvs.speed, dvs.special = 10, 10, 10
    return dvs, true, roll
  end

  -- Prevent a naturally shiny DV set from adding an extra 1/8192 chance on
  -- top of the selected rate, including when the selected rate is 1/8192.
  while isShiny(dvs) do
    dvs = reroll(random)
  end
  return dvs, false, roll
end

function ShinyOdds.record(game, species, level, dvs, roll)
  if not (love and love.filesystem and love.filesystem.getSaveDirectory) then
    return false
  end
  local ok, directory = pcall(love.filesystem.getSaveDirectory)
  if not ok or type(directory) ~= "string" or directory == "" then return false end
  local file = io.open(directory .. "/shiny_diagnostics.txt", "a")
  if not file then return false end
  local line = string.format(
    "game=%s species=%s level=%s rate=1/%d roll=%d shiny=%s dvs=%d/%d/%d/%d\n",
    tostring(game), tostring(species), tostring(level), rate, tonumber(roll) or 0,
    isShiny(dvs) and "true" or "false",
    tonumber(dvs.attack) or 0, tonumber(dvs.defense) or 0,
    tonumber(dvs.speed) or 0, tonumber(dvs.special) or 0)
  file:write(line)
  file:close()
  return true
end

return ShinyOdds
