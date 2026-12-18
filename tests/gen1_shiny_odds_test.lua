-- Gen 1 configurable virtual shiny odds: exact rate and Gen 2 DV pattern.
package.path = "./?.lua;./?/init.lua;" .. package.path

local S = require("tests.harness").suite("gen1 shiny odds")
local check, eq = S.check, S.eq
local Stats = require("src.pokemon.Stats")

local function scripted(values)
  local i = 0
  return function(a, b)
    i = i + 1
    local value = values[i]
    assert(value ~= nil, "scripted RNG exhausted at call " .. i)
    assert(value >= a and value <= b,
      ("scripted value %d outside [%d,%d]"):format(value, a, b))
    return value
  end
end

for _, rate in ipairs({ 1, 8, 512, 8192 }) do
  local dvs, shiny = Stats.randomDVs(scripted({ 1, 1 }), rate)
  check(shiny, "1/" .. rate .. " success roll creates a shiny")
  check(Stats.isShiny(dvs), "1/" .. rate .. " shiny has the canonical DV pattern")
  eq(dvs.defense, 10, "shiny Defense DV is 10")
  eq(dvs.speed, 10, "shiny Speed DV is 10")
  eq(dvs.special, 10, "shiny Special DV is 10")
  eq(dvs.hp, (dvs.attack % 2) * 8 + 4 + 2 + 0,
    "HP DV is recalculated from the shiny DVs")
end

do
  local dvs, shiny = Stats.randomDVs(scripted({ 2, 0, 0, 0, 0 }), 512)
  check(not shiny, "failed 1/512 roll stays non-shiny")
  check(not Stats.isShiny(dvs), "failed roll cannot become naturally shiny")
end

do
  local dvs, shiny = Stats.randomDVs(
    scripted({ 2, 2, 10, 10, 10, 0, 0, 0, 0 }), 512)
  check(not shiny, "failed roll rerolls an accidental natural shiny")
  check(not Stats.isShiny(dvs), "failed roll ends with non-shiny DVs")
end

S.finish()
