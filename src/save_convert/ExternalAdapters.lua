-- ExternalAdapters -- installs mainline DS, 3DS, and Switch save readers/writers
-- in the external save registry. Existing Gen 1-3 save conversion is unchanged.

local ExternalAdapters = {}
local installed = false

function ExternalAdapters.install(registry)
  registry = registry or require("src.save_convert.ExternalSave")
  if installed then return true end

  local Gen4Save = require("src.save_convert.Gen4Save")
  local Gen5Save = require("src.save_convert.Gen5Save")
  local Gen6Save = require("src.save_convert.Gen6Save")
  local Gen8Save = require("src.save_convert.Gen8Save")
  local Gen7bSave = require("src.save_convert.Gen7bSave")
  local Gen7Save = require("src.save_convert.Gen7Save")
  local Gen8BDSP = require("src.save_convert.Gen8BDSP")
  local Gen8LA = require("src.save_convert.Gen8LA")
  local Gen9SV = require("src.save_convert.Gen9SV")
  local Gen9ZA = require("src.save_convert.Gen9ZA")
  local adapters = {
    Gen4Save.adapter("nds_dp", "Diamond / Pearl save", "dp"),
    Gen4Save.adapter("nds_pt", "Platinum save", "pt"),
    Gen4Save.adapter("nds_hgss", "HeartGold / SoulSilver save", "hgss"),
    Gen5Save.adapter("nds_bw", "Black / White save", "Black / White"),
    Gen5Save.adapter("nds_b2w2", "Black 2 / White 2 save", "Black 2 / White 2"),
    Gen6Save.adapter("3ds_xy", "Pokémon X / Y save", "xy"),
    Gen6Save.adapter("3ds_oras", "Omega Ruby / Alpha Sapphire save", "oras"),
    Gen7Save.adapter("3ds_sm", "Sun / Moon save", "sm"),
    Gen7Save.adapter("3ds_usum", "Ultra Sun / Ultra Moon save", "usum"),
    Gen8BDSP.adapter("switch_bdsp", "Brilliant Diamond / Shining Pearl save"),
    Gen8LA.adapter("switch_legends_arceus", "Legends: Arceus save"),
    Gen9SV.adapter("switch_scarlet_violet", "Scarlet / Violet save"),
    Gen9ZA.adapter("switch_legends_za", "Legends: Z-A save"),
    { id = "switch_swsh", title = "Pokémon Sword / Shield save",
      identify = function(bytes) return Gen8Save.read(bytes) and 1 or false end,
      read = Gen8Save.read, write = Gen8Save.write },
    Gen7bSave.adapter("switch_letsgo", "Pokémon Let’s Go save"),
  }

  for _, adapter in ipairs(adapters) do
    local ok, why = registry.register(adapter)
    if not ok then return nil, why end
  end
  installed = true
  return true
end

return ExternalAdapters
