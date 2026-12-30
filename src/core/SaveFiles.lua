-- Persistent links to mainline Pokémon save files and direct adapter scans.
local SaveFiles = {}

SaveFiles.GAMES = {
  { id="red", name="Pokémon Red", generation=1, native=true },
  { id="blue", name="Pokémon Blue", generation=1, native=true },
  { id="yellow", name="Pokémon Yellow", generation=1, native=true },
  { id="gold", name="Pokémon Gold", generation=2, native=true },
  { id="silver", name="Pokémon Silver", generation=2, native=true },
  { id="crystal", name="Pokémon Crystal", generation=2, native=true },
  { id="ruby", name="Pokémon Ruby", generation=3, native=true },
  { id="sapphire", name="Pokémon Sapphire", generation=3, native=true },
  { id="emerald", name="Pokémon Emerald", generation=3, native=true },
  { id="firered", name="Pokémon FireRed", generation=3, native=true },
  { id="leafgreen", name="Pokémon LeafGreen", generation=3, native=true },
  { id="diamond", name="Pokémon Diamond", generation=4, adapter="nds_dp" },
  { id="pearl", name="Pokémon Pearl", generation=4, adapter="nds_dp" },
  { id="platinum", name="Pokémon Platinum", generation=4, adapter="nds_pt" },
  { id="heartgold", name="Pokémon HeartGold", generation=4, adapter="nds_hgss" },
  { id="soulsilver", name="Pokémon SoulSilver", generation=4, adapter="nds_hgss" },
  { id="black", name="Pokémon Black", generation=5, adapter="nds_bw" },
  { id="white", name="Pokémon White", generation=5, adapter="nds_bw" },
  { id="black2", name="Pokémon Black 2", generation=5, adapter="nds_b2w2" },
  { id="white2", name="Pokémon White 2", generation=5, adapter="nds_b2w2" },
  { id="x", name="Pokémon X", generation=6, adapter="3ds_xy" },
  { id="y", name="Pokémon Y", generation=6, adapter="3ds_xy" },
  { id="omegaruby", name="Pokémon Omega Ruby", generation=6, adapter="3ds_oras" },
  { id="alphasapphire", name="Pokémon Alpha Sapphire", generation=6, adapter="3ds_oras" },
  { id="sun", name="Pokémon Sun", generation=7, adapter="3ds_sm" },
  { id="moon", name="Pokémon Moon", generation=7, adapter="3ds_sm" },
  { id="ultrasun", name="Pokémon Ultra Sun", generation=7, adapter="3ds_usum" },
  { id="ultramoon", name="Pokémon Ultra Moon", generation=7, adapter="3ds_usum" },
  { id="letsgo_pikachu", name="Pokémon: Let's Go, Pikachu!", generation=7, adapter="switch_letsgo" },
  { id="letsgo_eevee", name="Pokémon: Let's Go, Eevee!", generation=7, adapter="switch_letsgo" },
  { id="sword", name="Pokémon Sword", generation=8, adapter="switch_swsh" },
  { id="shield", name="Pokémon Shield", generation=8, adapter="switch_swsh" },
  { id="brilliantdiamond", name="Pokémon Brilliant Diamond", generation=8, adapter="switch_bdsp" },
  { id="shiningpearl", name="Pokémon Shining Pearl", generation=8, adapter="switch_bdsp" },
  { id="legends_arceus", name="Pokémon Legends: Arceus", generation=8, adapter="switch_legends_arceus" },
  { id="scarlet", name="Pokémon Scarlet", generation=9, adapter="switch_scarlet_violet" },
  { id="violet", name="Pokémon Violet", generation=9, adapter="switch_scarlet_violet" },
  { id="legends_za", name="Pokémon Legends: Z-A", generation=9, adapter="switch_legends_za" },
}

local FILE = "save-files/linked-saves.tsv"
local byId = {}
for _, game in ipairs(SaveFiles.GAMES) do byId[game.id] = game end

local function paths()
  local fs = love and love.filesystem
  if not (fs and fs.read) then return {} end
  local ok, data = pcall(fs.read, FILE)
  if not ok or type(data) ~= "string" then return {} end
  local out = {}
  for line in data:gmatch("[^\r\n]+") do
    local id, path = line:match("^([%w_%-]+)\t(.*)$")
    if id and byId[id] and path ~= "" then out[id] = path end
  end
  return out
end

function SaveFiles.get(id)
  local game = byId[id]
  if not game then return nil end
  return game, paths()[id]
end

function SaveFiles.setPath(id, path)
  if not byId[id] then return nil, "Unknown Pokémon game." end
  local fs = love and love.filesystem
  if not (fs and fs.createDirectory and fs.write) then
    return nil, "G1R cannot access its settings folder."
  end
  local okDir, created = pcall(fs.createDirectory, "save-files")
  if not okDir or created == false then return nil, "Could not create the save links folder." end
  local all = paths()
  path = tostring(path or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if path == "" then all[id] = nil else all[id] = path end
  local lines = {}
  for _, game in ipairs(SaveFiles.GAMES) do
    if all[game.id] then lines[#lines + 1] = game.id .. "\t" .. all[game.id] end
  end
  local okWrite, wrote = pcall(fs.write, FILE, table.concat(lines, "\n"))
  if not okWrite or wrote == false or wrote == nil then
    return nil, "Could not save the selected file path."
  end
  return true
end

function SaveFiles.scan(id)
  local game, path = SaveFiles.get(id)
  if not game then return nil, "Unknown Pokémon game." end
  if not game.adapter then
    return nil, "A direct save adapter is not available for this game yet."
  end
  if not path or path == "" then return nil, "Choose this game's save file first." end

  local SaveData = require("src.core.SaveData")
  local file, openWhy = SaveData.openNative(path, "rb")
  if not file then return nil, "Could not open the linked save: " .. tostring(openWhy) end
  local size = file:seek("end")
  if not size or size < 1 or size > 64 * 1024 * 1024 then
    file:close()
    return nil, "The linked save is empty or larger than the 64 MB safety limit."
  end
  file:seek("set", 0)
  local bytes = file:read("*a")
  file:close()
  if type(bytes) ~= "string" then return nil, "Could not read the linked save." end

  local adapters = require("src.save_convert.ExternalAdapters")
  local installed, installWhy = adapters.install()
  if not installed then return nil, installWhy end
  local ExternalSave = require("src.save_convert.ExternalSave")
  local save, readWhy = ExternalSave.read(bytes, game.adapter, { path = path })
  if not save then return nil, readWhy end
  save.title = game.name
  save.source.title, save.source.generation, save.source.adapter = game.name, game.generation, game.adapter
  for _, record in ipairs(save.records) do
    if record.origin then
      record.origin.title, record.origin.generation, record.origin.adapter =
        game.name, game.generation, game.adapter
    end
  end

  local fs = SaveData.persistenceFs()
  if not fs then return nil, "G1R save storage is unavailable." end
  local ExternalDex = require("src.save_convert.ExternalDex")
  local index, indexWhy = ExternalDex.load(fs)
  if not index then return nil, indexWhy end
  local updated, syncWhy = ExternalDex.sync(index, save)
  if not updated then return nil, syncWhy end
  local saved, saveWhy = ExternalDex.save(fs, updated)
  if not saved then return nil, saveWhy end
  return true, #save.records
end

return SaveFiles
