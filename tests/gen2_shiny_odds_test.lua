-- Locked native Gen 2 shiny odds: 1/512, with genuine shiny DVs.
package.path = "./?.lua;./?/init.lua;" .. package.path

local S = require("tests.harness").suite("gen2 shiny odds")
local eq, check = S.eq, S.check
local ShinyOdds = require("src.core.gen2.ShinyOdds")
local Mon = require("src.battle.gen2.Mon")

local function sequence(values)
  local index = 0
  return function(low, high)
    index = index + 1
    local value = values[index]
    if value == nil then return low end
    return value
  end
end

local function shiny(dvs)
  return dvs.attack % 4 >= 2 and dvs.defense == 10
    and dvs.speed == 10 and dvs.special == 10
end

local oldRate = ShinyOdds.getRate()

-- The only supported rate is 1/512; old experimental save values normalize.
eq(#ShinyOdds.RATES, 1, "only one shiny rate is available")
eq(ShinyOdds.RATES[1], 512, "the available rate is 1/512")
eq(ShinyOdds.normalize(512), 512, "keeps 1/512")
eq(ShinyOdds.normalize(nil), 512, "missing setting defaults to 1/512")
eq(ShinyOdds.normalize(1), 512, "old 1/1 setting resets to 1/512")
eq(ShinyOdds.normalize(8), 512, "old 1/8 setting resets to 1/512")
eq(ShinyOdds.normalize(8192), 512, "old 1/8192 setting resets to 1/512")
eq(ShinyOdds.normalize(64), 512, "unsupported setting falls back to 1/512")

-- A successful 1/512 roll produces the real Gen 2 shiny DV pattern.
ShinyOdds.setRate(512)
local dvs = { attack = 1, defense = 2, speed = 3, special = 4 }
local forced, success, roll = ShinyOdds.apply(dvs, function()
  error("successful odds must not reroll")
end, sequence({ 1, 1 }))
eq(success, true, "successful 1/512 roll")
eq(roll, 1, "records successful roll")
check(shiny(forced), "successful roll produces native shiny DVs")

-- A failed roll leaves ordinary DVs unchanged.
dvs = { attack = 1, defense = 2, speed = 3, special = 4 }
local ordinary = dvs
local failed, failedSuccess, failedRoll = ShinyOdds.apply(dvs, function()
  error("ordinary DVs should not need rerolling")
end, sequence({ 2 }))
eq(failedSuccess, false, "failed 1/512 roll stays non-shiny")
eq(failedRoll, 2, "records failed roll")
eq(failed, ordinary, "keeps ordinary DVs on a failed roll")
check(not shiny(failed), "failed roll is not shiny")

-- A natural shiny DV set after a failed odds roll is rerolled, preventing an
-- extra native 1/8192 chance from being added to the selected 1/512 rate.
local natural = { attack = 7, defense = 10, speed = 10, special = 10 }
local rerolled, naturalSuccess = ShinyOdds.apply(natural, function(random)
  return Mon.randomDVs(random)
end, sequence({ 2, 0, 0, 0, 0 }))
eq(naturalSuccess, false, "natural shiny did not pass the selected roll")
check(not shiny(rerolled), "accidental natural shiny is rerolled")

-- The actual party-member builder applies the locked odds for all three games.
do
  local GameVersion = require("src.core.GameVersion")
  local oldVersion, oldLove = GameVersion.get(), love
  local data = {
    pokemon = {
      TESTMON = {
        name = "TESTMON",
        baseStats = {
          hp = 50, attack = 50, defense = 50, speed = 50,
          specialAttack = 50, specialDefense = 50,
        },
        types = { "NORMAL" },
      },
    },
    moves = {},
  }
  local function build(version, values)
    GameVersion.set(version)
    ShinyOdds.setRate(512)
    local index = 0
    love = { math = { random = function(low, high)
      index = index + 1
      local value = values[index]
      return value == nil and low or value
    end } }
    return assert(Mon.new(data, "TESTMON", 5))
  end

  for _, version in ipairs({ "gold", "silver", "crystal" }) do
    local forcedMon = build(version, { 0, 0, 0, 0, 1, 1 })
    check(forcedMon.shiny, version .. " generated mon is visibly shiny")
    check(shiny(forcedMon.dvs), version .. " generated mon has native shiny DVs")

    local normalMon = build(version, { 1, 2, 3, 4, 2 })
    eq(normalMon.shiny, false, version .. " failed roll stays non-shiny")
    check(not shiny(normalMon.dvs), version .. " failed roll has ordinary DVs")

    local inheritedDvs = { attack = 7, defense = 10, speed = 10, special = 10 }
    local inherited = Mon.new(data, "TESTMON", 5, { dvs = inheritedDvs })
    check(inherited.shiny, version .. " existing shiny DVs stay shiny")
    eq(inherited.dvs.attack, 7, version .. " existing DVs are not rerolled")
  end
  GameVersion.set(oldVersion)
  love = oldLove
end

ShinyOdds.setRate(oldRate)
S.finish()
